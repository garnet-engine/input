module Garnet::Input
  # Bit indices for a standard-mapped gamepad.
  enum GamepadButton
    A
    B
    X
    Y
    LeftBumper
    RightBumper
    Back
    Start
    Guide
    LeftThumb
    RightThumb
    DpadUp
    DpadRight
    DpadDown
    DpadLeft
  end

  # Normalized standard gamepad layout. Stick Y grows downward and triggers rest at -1.
  record GamepadSample, buttons : UInt16, axes : StaticArray(Float32, 6) do
    NEUTRAL = new(0_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32])

    # Returns a raw sample whose sticks read exactly (*move_x*, *move_y*) and
    # (*look_x*, *look_y*) after `Gamepad`'s radial *dead_zone*, so scripted or
    # piloted input can steer at a precise speed through the live input path.
    # Stick Y grows downward, as in any host sample; triggers rest.
    #
    # ```
    # devices.gamepad(0, Garnet::Input::GamepadSample.reading(0.5, 0)) # move reads 0.5
    # ```
    def self.reading(move_x : Number, move_y : Number, look_x : Number = 0, look_y : Number = 0, *,
                     buttons : UInt16 = 0_u16, dead_zone : Float64 = Gamepad::DEAD_ZONE) : self
      mx, my = undead(move_x.to_f64, move_y.to_f64, dead_zone)
      lx, ly = undead(look_x.to_f64, look_y.to_f64, dead_zone)
      new(buttons, StaticArray[mx, my, lx, ly, -1_f32, -1_f32])
    end

    # The stick at axes *index* and *index* + 1 (0 for move, 2 for look) as
    # `Gamepad` reads it after the radial *dead_zone*, in sample orientation.
    def reading(index : Int32, dead_zone : Float64 = Gamepad::DEAD_ZONE) : Tuple(Float32, Float32)
      x, y = axes[index].to_f64, axes[index + 1].to_f64
      magnitude = ::Math.hypot(x, y)
      return {0_f32, 0_f32} unless magnitude.finite? && magnitude > dead_zone
      strength = ({magnitude, 1.0}.min - dead_zone) / (1.0 - dead_zone)
      {(x * strength / magnitude).to_f32, (y * strength / magnitude).to_f32}
    end

    private def self.undead(x : Float64, y : Float64, dead_zone : Float64) : Tuple(Float32, Float32)
      magnitude = ::Math.hypot(x, y)
      return {0_f32, 0_f32} unless magnitude.finite? && magnitude > 1e-9
      reach = dead_zone + (1.0 - dead_zone) * {magnitude, 1.0}.min
      {(x / magnitude * reach).to_f32, (y / magnitude * reach).to_f32}
    end

    def self.mapped(buttons : StaticArray(UInt8, 15), axes : StaticArray(Float32, 6)) : self
      mask = 0_u16
      buttons.each_with_index { |value, index| mask |= 1_u16 << index unless value.zero? }
      new(mask, axes)
    end
  end

  # Suppresses a digital action until it is released after focus or context changes.
  class ReleaseGate
    @blocked = true

    def block : Nil
      @blocked = true
    end

    def sample(held : Bool, *, focused = true) : Bool
      unless focused
        block
        return false
      end
      @blocked = false unless held
      held && !@blocked
    end
  end

  # A normalized pad with press edges, radial dead zones and focus-safe triggers.
  class Gamepad
    # Default radial stick dead zone.
    DEAD_ZONE = 0.20

    getter move = {0.0, 0.0}
    getter look = {0.0, 0.0}
    # Left and right analog trigger levels in the range 0 to 1.
    getter triggers = {0_f32, 0_f32}
    @id : Int32?
    @focused = false
    @buttons = 0_u16
    @blocked_buttons = 0_u16
    @pressed = 0_u16
    @right_trigger = false
    @right_gate = ReleaseGate.new
    private TRIGGER_REST = 0.05_f32
    @block_move = false
    @block_look = false
    @block_left = false
    @block_right = false

    def initialize(@dead_zone = DEAD_ZONE, @trigger_threshold = -0.30)
      unless 0 <= @dead_zone < 1 && -1 <= @trigger_threshold < 1
        raise ArgumentError.new("Invalid gamepad dead zone or trigger threshold")
      end
    end

    def connected? : Bool
      !@id.nil?
    end

    # Feeds one host sample. Attach and focus transitions never synthesize presses.
    def sample(id : Int32?, state : GamepadSample?, *, focused = true) : Nil
      state = nil unless id
      fresh = id != @id || !@focused
      @id = state ? id : nil
      @focused = focused && !state.nil?
      @pressed = 0_u16
      @move = @look = {0.0, 0.0}
      @triggers = {0_f32, 0_f32}
      unless state && focused
        @buttons = 0_u16
        @right_trigger = false
        @right_gate.block
        return
      end

      @pressed = state.buttons & ~@buttons unless fresh
      @buttons = state.buttons
      @blocked_buttons = @buttons if fresh
      @blocked_buttons &= @buttons
      @move = stick(state.axes[0], -state.axes[1])
      @look = stick(state.axes[2], -state.axes[3])
      filter_axes(state)
      @right_trigger = state.axes[5] > @trigger_threshold
      @right_gate.block if fresh
      @right_trigger_active = @right_gate.sample(@right_trigger)
    end

    private def filter_axes(state)
      left, right = trigger_level(state.axes[4]), trigger_level(state.axes[5])
      @block_move &&= @move != {0.0, 0.0}
      @block_look &&= @look != {0.0, 0.0}
      @block_left &&= left > TRIGGER_REST
      @block_right &&= right > TRIGGER_REST
      @move = {0.0, 0.0} if @block_move
      @look = {0.0, 0.0} if @block_look
      @triggers = {@block_left ? 0_f32 : left, @block_right ? 0_f32 : right}
    end

    @right_trigger_active = false

    def pressed?(button : Int32) : Bool
      0 <= button < 16 && @pressed.bit(button) == 1
    end

    # True for one sample when a focused, connected device presses *button*.
    def pressed?(button : GamepadButton) : Bool
      pressed?(button.value)
    end

    # True while *button* is held. A button held during attach or focus
    # recovery must be released before it can become active.
    def held?(button : GamepadButton) : Bool
      (@buttons & ~@blocked_buttons).bit(button.value) == 1
    end

    # A handled press stays unavailable to subsequent routes until physical release.
    def claim(button : GamepadButton, & : -> Bool) : Bool
      return false unless pressed?(button) && yield
      mask = 1_u16 << button.value
      @pressed &= ~mask
      @blocked_buttons |= mask
      true
    end

    def right_trigger? : Bool
      @right_trigger && @right_trigger_active
    end

    # Where `#rumble` records effects. `Devices` sets it on every pad in
    # `Devices#gamepads`; a standalone pad has none and cannot rumble.
    property haptics : Haptics? = nil

    # Asks this pad to rumble (see `Haptics#rumble`): *low* and *high* motor
    # strengths from 0 to 1 for *duration*, plus trigger motors where the pad
    # has them. Returns whether the pad is connected and reported it can
    # play the effect.
    #
    # ```
    # devices.gamepads[id].rumble(0.8, 0.3, 150.milliseconds)
    # ```
    def rumble(low : Number, high : Number, duration : Time::Span, *,
               left_trigger : Number = 0, right_trigger : Number = 0) : Bool
      id, haptics = @id, @haptics
      return false unless id && haptics
      haptics.rumble(id, low, high, duration, left_trigger: left_trigger, right_trigger: right_trigger)
    end

    # Stops this pad's rumble. Returns whether it supports any.
    def stop_rumble : Bool
      id, haptics = @id, @haptics
      return false unless id && haptics
      haptics.stop(id)
    end

    # What this pad can play, as its host reports it.
    def haptic_features : HapticFeatures
      id, haptics = @id, @haptics
      return HapticFeatures::None unless id && haptics
      haptics.features(id)
    end

    # Consume the entire sample after routing a full-screen menu. Each
    # held control must independently return to rest before gameplay can
    # see it again, even if the menu closes during this sample.
    def claim_all : Nil
      @blocked_buttons |= @buttons
      @pressed = 0_u16
      @block_move ||= @move != {0.0, 0.0}
      @block_look ||= @look != {0.0, 0.0}
      @block_left ||= @triggers[0] > TRIGGER_REST
      @block_right ||= @triggers[1] > TRIGGER_REST
      @move = @look = {0.0, 0.0}
      @triggers = {0_f32, 0_f32}
      suppress_right_trigger
    end

    def suppress_right_trigger : Nil
      @right_gate.block if @right_trigger
      @right_trigger_active = false
    end

    private def trigger_level(axis : Float32) : Float32
      axis.finite? ? ((axis + 1_f32) * 0.5_f32).clamp(0_f32, 1_f32) : 0_f32
    end

    private def stick(x, y) : Tuple(Float64, Float64)
      magnitude = ::Math.hypot(x.to_f64, y.to_f64)
      return {0.0, 0.0} unless magnitude.finite? && magnitude > @dead_zone
      strength = ({magnitude, 1.0}.min - @dead_zone) / (1.0 - @dead_zone)
      {x * strength / magnitude, y * strength / magnitude}
    end
  end

  # Feeds a simulation action map after the host-selected first route (usually UI).
  class ActionGamepad < Gamepad
    @device : Int32?
    @forwarded = 0_u16
    @trigger_gates = {ReleaseGate.new, ReleaseGate.new}

    def initialize(@actions : Actions, &@route : Int32, Gamepad ->)
      super()
    end

    def initialize(actions : Actions)
      initialize(actions) { }
    end

    def sample(id : Int32?, state : GamepadSample?, *, focused = true) : Nil
      super
      if (previous = @device) && previous != id
        feed(previous, false)
      end
      @device = id
      return unless id
      @route.call(id, self) if focused && state
      feed(id, focused && !state.nil?)
    end

    private def feed(id : Int32, active : Bool) : Nil
      GamepadButton.each do |button|
        down = active && held?(button)
        mask = 1_u16 << button.value
        next if down == ((@forwarded & mask) != 0)
        @actions.button(Control.new(:button, button.value, id), down)
        @forwarded ^= mask
      end
      left = @trigger_gates[0].sample(triggers[0] > TRIGGER_REST, focused: active) ? triggers[0] : 0_f32
      right = @trigger_gates[1].sample(triggers[1] > TRIGGER_REST, focused: active) ? triggers[1] : 0_f32
      {move[0], move[1], look[0], look[1], left, right}.each_with_index do |value, axis|
        control = Control.new(:axis, axis, id)
        active ? @actions.analog(control, value.to_f32) : @actions.clear_axis(control)
      end
    end
  end

  # Tracks connected pads and explicit player assignments. Disconnect releases the
  # assignment so a reused native device ID cannot silently inherit a seat.
  class Gamepads(T)
    @devices = {} of Int32 => T
    @seats = {} of Int32 => Int32
    @connections = [] of Tuple(Int32, Bool)
    @generations = {} of Int32 => UInt64

    def initialize
      initialize { T.new }
    end

    def initialize(&@factory : -> T)
    end

    # Applies current host samples. Hosts with reusable device IDs can supply a
    # generation that changes whenever a device in a slot disconnects.
    def poll(samples : Hash(Int32, GamepadSample), *, focused = true, generations : Hash(Int32, UInt64)? = nil) : Nil
      @devices.keys.each do |id|
        disconnect(id) if !samples.has_key?(id) || @generations[id]? != generations.try(&.[id]?)
      end
      samples.each do |id, state|
        if generation = generations.try(&.[id]?)
          @generations[id] = generation
        end
        sample(id, state, focused: focused)
      end
    end

    # Updates one device from a callback without disturbing other devices.
    def sample(id : Int32, state : GamepadSample, *, focused = true) : Nil
      pad = @devices[id]? || begin
        device = @factory.call
        @devices[id] = device
        @connections << {id, true}
        device
      end
      pad.sample(id, state, focused: focused)
    end

    # Use on focus loss even if no snapshots arrive while the host is suspended.
    def blur : Nil
      each { |id, pad| pad.sample(id, GamepadSample::NEUTRAL, focused: false) }
    end

    def disconnect(id : Int32) : Nil
      if pad = @devices.delete(id)
        pad.sample(nil, nil)
        @seats.delete(id)
        @generations.delete(id)
        @connections << {id, false}
      end
    end

    # Yields device IDs and their new connection state in arrival order.
    def drain_connections(& : Int32, Bool ->) : Nil
      pending = @connections
      @connections = [] of Tuple(Int32, Bool)
      pending.each { |(id, connected)| yield id, connected }
    end

    def each(& : Int32, T ->) : Nil
      @devices.each { |id, pad| yield id, pad }
    end

    def each_assigned(& : Int32, T ->) : Nil
      @seats.each { |id, player| yield player, @devices[id] }
    end

    def [](id : Int32) : T
      @devices[id]
    end

    def player(id : Int32) : Int32?
      @seats[id]?
    end

    def device(player : Int32) : Int32?
      @seats.key_for?(player)
    end

    def assign(id : Int32, player : Int32) : Bool
      return false if player < 0 || !@devices.has_key?(id) || @seats.has_key?(id) || device(player)
      @seats[id] = player
      true
    end

    # Closes a lobby seat and shifts the higher slots down to match the lobby roster.
    def remove_player(player : Int32) : Nil
      @seats.reject! { |_, slot| slot == player }
      @seats.transform_values! { |slot| slot > player ? slot - 1 : slot }
    end
  end
end
