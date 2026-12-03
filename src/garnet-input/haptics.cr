module Garnet::Input
  # Haptic effects a gamepad can play.
  @[Flags]
  enum HapticFeatures : UInt8
    # Low- and high-frequency body motors (`Rumble#low`, `Rumble#high`).
    Rumble
    # Motors in the triggers (`Rumble#left_trigger`, `Rumble#right_trigger`),
    # as on Xbox One and Series controllers.
    TriggerRumble
  end

  # One rumble effect: motor strengths from 0 to 1 held for *duration*.
  #
  # *low* drives the low-frequency (heavy, usually left) motor and *high* the
  # high-frequency (light, usually right) one. A zero effect, or one with a
  # zero duration, stops the device's rumble.
  record Rumble, low : Float32 = 0_f32, high : Float32 = 0_f32, left_trigger : Float32 = 0_f32,
    right_trigger : Float32 = 0_f32, duration : Time::Span = Time::Span.zero do
    # Stops rumbling.
    NONE = new

    # Builds an effect, clamping strengths to 0..1 (non-finite values read 0)
    # and negative durations to zero.
    def self.clamped(low : Number, high : Number, duration : Time::Span, left_trigger : Number = 0,
                     right_trigger : Number = 0) : self
      new(unit(low), unit(high), unit(left_trigger), unit(right_trigger), {duration, Time::Span.zero}.max)
    end

    # Reports whether this effect stops rumbling.
    def stop? : Bool
      duration <= Time::Span.zero || (low == 0 && high == 0 && left_trigger == 0 && right_trigger == 0)
    end

    private def self.unit(value : Number) : Float32
      value = value.to_f32
      value.finite? ? value.clamp(0_f32, 1_f32) : 0_f32
    end
  end

  # A rumble effect that gameplay asked gamepad *device* to play.
  record HapticRequest, device : Int32, rumble : Rumble

  # Haptic output for every gamepad of one `Devices`.
  #
  # Gameplay asks for effects with `#rumble` and `#stop` (or `Gamepad#rumble`
  # on a pad from `Devices#gamepads`). Requests are recorded, not played:
  # `#requests` lists those made since the last `Devices#update`, and the
  # host's `HapticsDriver` plays them on real hardware after the frame. A
  # world without a host (a headless test, a replay) records requests the
  # same way, so specs can assert them, and `Devices#record` writes them into
  # the tape.
  #
  # The host also reports what each connected pad supports (`#features`). A
  # request is recorded even when the pad (or the host) can't play it;
  # `#rumble` returns whether it can.
  class Haptics
    @features = {} of Int32 => HapticFeatures
    @requests = [] of HapticRequest
    # Requests made since this `Haptics` was created; drivers use it to
    # find the ones they haven't played.
    getter sequence = 0_u64

    # Reports what gamepad *device* can play, as the host last reported it.
    def features(device : Int32) : HapticFeatures
      @features[device]? || HapticFeatures::None
    end

    # Records what gamepad *device* can play. Hosts call it (through
    # `HapticsDriver#sync`); `HapticFeatures::None` forgets the device.
    def support(device : Int32, features : HapticFeatures) : Nil
      features.none? ? @features.delete(device) : (@features[device] = features)
    end

    # Asks gamepad *device* to rumble: *low* and *high* motor strengths from
    # 0 to 1 for *duration*, plus trigger motors where the pad has them. A new
    # effect replaces the device's current one. Returns whether the device
    # reported it can play it (`HapticFeatures::Rumble`, or `TriggerRumble`
    # for a trigger-only effect).
    def rumble(device : Int32, low : Number, high : Number, duration : Time::Span, *,
               left_trigger : Number = 0, right_trigger : Number = 0) : Bool
      play(device, Rumble.clamped(low, high, duration, left_trigger, right_trigger))
    end

    # Records *rumble* for gamepad *device*. See `#rumble`.
    def play(device : Int32, rumble : Rumble) : Bool
      @requests << HapticRequest.new(device, rumble)
      @sequence += 1
      supports = features(device)
      return true if rumble.stop? && !supports.none?
      body = rumble.low > 0 || rumble.high > 0
      triggers = rumble.left_trigger > 0 || rumble.right_trigger > 0
      (body && supports.rumble?) || (triggers && supports.trigger_rumble?)
    end

    # Stops gamepad *device*'s rumble. Returns whether it supports any.
    def stop(device : Int32) : Bool
      play(device, Rumble::NONE)
    end

    # Requests made since the last `Devices#update`, in order.
    def requests : Array(HapticRequest)
      @requests.dup
    end

    # Yields the requests made after *sequence* (a previous `#sequence`)
    # that are still in `#requests`, in order.
    def each_since(sequence : UInt64, & : HapticRequest ->) : Nil
      first = sequence.to_i64 + @requests.size - @sequence.to_i64
      start = first.clamp(0_i64, @requests.size.to_i64).to_i
      @requests.each(within: start..) { |request| yield request }
    end

    protected def begin_frame : Array(HapticRequest)
      done = @requests
      @requests = [] of HapticRequest
      done
    end
  end

  # Plays haptic effects on real hardware.
  #
  # Platform backends (SDL, XInput, GameController) implement it; a
  # `HapticsDriver` feeds it the requests gameplay recorded on `Haptics`.
  module HapticOutput
    # What gamepad *device* can play.
    abstract def haptic_features(device : Int32) : HapticFeatures

    # Starts *rumble* on gamepad *device*, replacing any current effect.
    # `Rumble::NONE` (or any `Rumble#stop?` effect) stops it. Backends may use
    # `Rumble#duration` as a safety limit; the driver stops each effect when
    # its duration ends.
    abstract def rumble(device : Int32, rumble : Rumble) : Nil
  end

  # Plays a `Haptics`' requests through a `HapticOutput`. Hosts call `#sync`
  # once per frame, after the world's frame.
  #
  # The driver reports each connected pad's features to `Haptics`, plays new
  # requests on pads that support them, stops each effect when its duration
  # ends (so backends without timed effects, such as XInput, still stop),
  # and stops everything while the window is unfocused.
  class HapticsDriver
    @played = 0_u64
    @active = {} of Int32 => Time::Instant

    def initialize(@output : HapticOutput)
    end

    # Pads whose effect is still playing.
    def active : Array(Int32)
      @active.keys
    end

    # Syncs *haptics* with the output for the pads in *devices* (the
    # connected gamepad ids). *now* is the host clock.
    def sync(haptics : Haptics, devices : Enumerable(Int32), *, focused : Bool = true,
             now : Time::Instant = Time.instant) : Nil
      connected = devices.to_a
      connected.each { |id| haptics.support(id, @output.haptic_features(id)) }
      @active.reject! { |id, _| !connected.includes?(id) }
      haptics.each_since(@played) do |request|
        next unless focused
        id = request.device
        next if !connected.includes?(id) || haptics.features(id).none?
        @output.rumble(id, request.rumble)
        if request.rumble.stop?
          @active.delete(id)
        else
          @active[id] = now + request.rumble.duration
        end
      end
      @played = haptics.sequence
      @active.reject! do |id, ends|
        next false if focused && now < ends
        @output.rumble(id, Rumble::NONE)
        true
      end
    end

    # Stops every playing effect, for host shutdown.
    def stop : Nil
      @active.each_key { |id| @output.rumble(id, Rumble::NONE) }
      @active.clear
    end
  end
end
