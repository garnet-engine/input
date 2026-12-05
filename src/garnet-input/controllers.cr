module Garnet::Input
  # Hardware identity and sensor capabilities of a connected gamepad.
  record GamepadInfo,
    name : String = "",
    kind : DeviceKind = DeviceKind::GenericGamepad,
    vendor_id : UInt16 = 0_u16,
    product_id : UInt16 = 0_u16,
    has_gyro : Bool = false,
    has_accel : Bool = false,
    has_touchpad : Bool = false,
    has_led : Bool = false,
    has_adaptive_triggers : Bool = false

  # Latest gyroscope (rad/s) and accelerometer (m/s^2) readings from a gamepad IMU.
  record GamepadMotion,
    gyro : Tuple(Float32, Float32, Float32) = {0_f32, 0_f32, 0_f32},
    accel : Tuple(Float32, Float32, Float32) = {0_f32, 0_f32, 0_f32},
    timestamp : Float64 = 0.0 do
    ZERO = new
  end

  # RGB light-bar / LED color for controllers that support it (DualSense, DualShock 4, etc.).
  record ControllerLED, r : UInt8, g : UInt8, b : UInt8

  # Which analog trigger an adaptive trigger effect targets.
  enum TriggerSide
    Left
    Right
  end

  # Adaptive trigger resistance profile (for example DualSense triggers).
  enum TriggerEffectKind
    Off
    Feedback
    Weapon
    Vibration
  end

  # Parameterized adaptive trigger effect (normalized positions/strengths in `0..1`).
  record TriggerEffect,
    kind : TriggerEffectKind = TriggerEffectKind::Off,
    position : Float32 = 0_f32,
    end_position : Float32 = 1_f32,
    strength : Float32 = 0_f32,
    frequency : Float32 = 0_f32 do
    OFF = new

    def self.off : self
      OFF
    end

    def self.feedback(position : Number, strength : Number) : self
      new(TriggerEffectKind::Feedback, unit(position), 1_f32, unit(strength), 0_f32)
    end

    def self.weapon(start_position : Number, end_position : Number, strength : Number) : self
      s = unit(start_position)
      e = {unit(end_position), s}.max
      new(TriggerEffectKind::Weapon, s, e, unit(strength), 0_f32)
    end

    def self.vibration(position : Number, strength : Number, frequency : Number) : self
      freq = frequency.to_f32
      new(TriggerEffectKind::Vibration, unit(position), 1_f32, unit(strength), freq.finite? ? freq.clamp(0_f32, 255_f32) : 0_f32)
    end

    private def self.unit(value : Number) : Float32
      v = value.to_f32
      v.finite? ? v.clamp(0_f32, 1_f32) : 0_f32
    end
  end

  # Files dropped onto the application window from the OS file manager.
  record FileDropEvent, paths : Array(String)

  # Tracks ordered action sequences (fighting-game motions, combo chains, cheat codes)
  # within a per-step tick window.
  class SequenceTracker
    private class Entry
      getter steps : Array(Symbol)
      getter window_ticks : Int32
      property progress = 0
      property elapsed = 0
      property? triggered = false

      def initialize(@steps : Array(Symbol), @window_ticks : Int32)
      end
    end

    @entries = {} of Symbol => Entry

    # Registers an ordered *steps* sequence under *name*. Each subsequent step must
    # be pressed within *window_ticks* of the previous step.
    def register(name : Symbol, steps : Enumerable(Symbol), *, window_ticks : Int32 = 20) : self
      list = steps.to_a
      raise ArgumentError.new("Sequence combo requires at least two steps") if list.size < 2
      raise ArgumentError.new("window_ticks must be positive") unless window_ticks > 0
      @entries[name] = Entry.new(list, window_ticks)
      self
    end

    # Advances every registered sequence against *actions* for one input tick.
    def update(actions : Actions) : Nil
      @entries.each_value do |entry|
        entry.triggered = false
        if entry.progress > 0
          entry.elapsed += 1
          if entry.elapsed > entry.window_ticks
            entry.progress = 0
            entry.elapsed = 0
          end
        end

        expected = entry.steps[entry.progress]
        if actions.pressed?(expected)
          entry.progress += 1
          entry.elapsed = 0
          if entry.progress >= entry.steps.size
            entry.triggered = true
            entry.progress = 0
          end
        elsif entry.progress > 0 && actions.pressed?(entry.steps[0])
          entry.progress = 1
          entry.elapsed = 0
        end
      end
    end

    # Reports whether sequence *name* completed on the latest `#update`.
    def triggered?(name : Symbol) : Bool
      @entries[name]?.try(&.triggered?) || false
    end

    # Resets all in-progress sequences.
    def reset : Nil
      @entries.each_value do |entry|
        entry.progress = 0
        entry.elapsed = 0
        entry.triggered = false
      end
    end
  end

  # Accessibility helper turning a digital press into a persistent toggle state.
  class ToggleState
    getter? active = false

    def initialize(@active : Bool = false)
    end

    # Flips `#active?` whenever *pressed* is true and returns the new state.
    def update(pressed : Bool) : Bool
      @active = !@active if pressed
      @active
    end

    def reset(active : Bool = false) : Nil
      @active = active
    end
  end

  # Keeps a boolean condition (such as grounded state for jumping) valid for a
  # short grace window of *duration_ticks* after it turns false.
  class CoyoteWindow
    getter duration_ticks : Int32
    @remaining = 0

    def initialize(@duration_ticks : Int32 = 6)
      raise ArgumentError.new("duration_ticks must be nonnegative") if @duration_ticks < 0
    end

    # Updates the window for one tick: resets to `#duration_ticks` when *condition* is true,
    # otherwise counts down toward zero.
    def update(condition : Bool) : Bool
      if condition
        @remaining = @duration_ticks + 1
      elsif @remaining > 0
        @remaining -= 1
      end
      active?
    end

    def active? : Bool
      @remaining > 0
    end

    # Consumes the remaining grace window (for example after jumping).
    def consume! : Nil
      @remaining = 0
    end
  end
end
