require "json"

module Garnet::Input
  # Kind of digital action trigger evaluated across ticks.
  enum TriggerKind
    # Fires on the tick the control transitions from up to down.
    Press
    # Fires once the control stays held for `duration_ticks`.
    Hold
    # Fires on release if held for at most `duration_ticks`.
    Tap
    # Fires when pressed `count` times with at most `max_gap_ticks` between presses.
    MultiTap
    # Fires on press only while `chord_action` is held.
    Chord
    # Fires on press and then every `interval_ticks` while held.
    Pulse
  end

  # Serializable digital trigger specification.
  struct Trigger
    include JSON::Serializable

    getter kind : TriggerKind
    getter duration_ticks : Int32
    getter count : Int32
    getter max_gap_ticks : Int32
    getter interval_ticks : Int32
    getter chord_action : String?

    def initialize(
      @kind : TriggerKind = TriggerKind::Press,
      @duration_ticks : Int32 = 15,
      @count : Int32 = 2,
      @max_gap_ticks : Int32 = 15,
      @interval_ticks : Int32 = 10,
      @chord_action : String? = nil,
    )
    end

    def self.press : self
      new(TriggerKind::Press)
    end

    def self.hold(duration_ticks : Int32) : self
      raise ArgumentError.new("duration_ticks must be positive") unless duration_ticks > 0
      new(TriggerKind::Hold, duration_ticks: duration_ticks)
    end

    def self.tap(max_ticks : Int32) : self
      raise ArgumentError.new("max_ticks must be positive") unless max_ticks > 0
      new(TriggerKind::Tap, duration_ticks: max_ticks)
    end

    def self.multi_tap(count : Int32 = 2, max_gap_ticks : Int32 = 15) : self
      raise ArgumentError.new("count must be >= 2 and max_gap_ticks > 0") unless count >= 2 && max_gap_ticks > 0
      new(TriggerKind::MultiTap, count: count, max_gap_ticks: max_gap_ticks)
    end

    def self.chord(action : Symbol | String) : self
      new(TriggerKind::Chord, chord_action: action.to_s)
    end

    def self.pulse(interval_ticks : Int32) : self
      raise ArgumentError.new("interval_ticks must be positive") unless interval_ticks > 0
      new(TriggerKind::Pulse, interval_ticks: interval_ticks)
    end
  end

  # Per-action runtime state for deterministic tick-based trigger evaluation.
  class TriggerState
    @held_ticks = 0
    @hold_fired = false
    @tap_count = 0
    @ticks_since_tap = 0
    @triggered = false

    def triggered? : Bool
      @triggered
    end

    def reset : Nil
      @held_ticks = 0
      @hold_fired = false
      @tap_count = 0
      @ticks_since_tap = 0
      @triggered = false
    end

    # Advances the trigger state by one input tick.
    def update(trigger : Trigger, pressed : Bool, held : Bool, released : Bool, chord_held : Bool = false) : Bool
      @triggered = case trigger.kind
                   in .press?     then pressed
                   in .hold?      then eval_hold(trigger.duration_ticks, held)
                   in .tap?       then eval_tap(trigger.duration_ticks, pressed, held, released)
                   in .multi_tap? then eval_multi_tap(trigger.count, trigger.max_gap_ticks, pressed)
                   in .chord?     then pressed && chord_held
                   in .pulse?     then eval_pulse(trigger.interval_ticks, pressed, held)
                   end
    end

    private def eval_hold(duration : Int32, held : Bool) : Bool
      if held
        @held_ticks += 1
        if !@hold_fired && @held_ticks >= duration
          @hold_fired = true
          return true
        end
      else
        @held_ticks = 0
        @hold_fired = false
      end
      false
    end

    private def eval_tap(max_ticks : Int32, pressed : Bool, held : Bool, released : Bool) : Bool
      if pressed
        @held_ticks = 1
        false
      elsif held
        @held_ticks += 1
        false
      elsif released
        fired = @held_ticks > 0 && @held_ticks <= max_ticks
        @held_ticks = 0
        fired
      else
        @held_ticks = 0
        false
      end
    end

    private def eval_multi_tap(target_count : Int32, max_gap : Int32, pressed : Bool) : Bool
      if @tap_count > 0
        @ticks_since_tap += 1
        if @ticks_since_tap > max_gap
          @tap_count = 0
          @ticks_since_tap = 0
        end
      end
      return false unless pressed
      @tap_count += 1
      @ticks_since_tap = 0
      return false unless @tap_count >= target_count
      @tap_count = 0
      true
    end

    private def eval_pulse(interval : Int32, pressed : Bool, held : Bool) : Bool
      if pressed
        @held_ticks = 0
        return true
      end
      if held
        @held_ticks += 1
        if @held_ticks >= interval
          @held_ticks = 0
          return true
        end
      else
        @held_ticks = 0
      end
      false
    end
  end

  # Kind of analog axis modifier.
  enum ModifierKind
    Invert
    Scale
    Deadzone
    Clamp
    Curve
  end

  # Curve control point mapping input `[0, 1]` to output `[0, 1]`.
  record CurvePoint, x : Float32, y : Float32 do
    include JSON::Serializable
  end

  # Serializable value modifier applied in sequence to axis readings.
  struct Modifier
    include JSON::Serializable

    getter kind : ModifierKind
    getter scale : Float32
    getter inner : Float32
    getter outer : Float32
    getter min : Float32
    getter max : Float32
    getter points : Array(CurvePoint)

    def initialize(
      @kind : ModifierKind,
      @scale : Float32 = 1_f32,
      @inner : Float32 = 0.1_f32,
      @outer : Float32 = 1_f32,
      @min : Float32 = -1_f32,
      @max : Float32 = 1_f32,
      @points : Array(CurvePoint) = [] of CurvePoint,
    )
    end

    def self.invert : self
      new(ModifierKind::Invert)
    end

    def self.scale(factor : Float32) : self
      raise ArgumentError.new("Scale factor must be finite") unless factor.finite?
      new(ModifierKind::Scale, scale: factor)
    end

    def self.deadzone(inner : Float32, outer : Float32 = 1_f32) : self
      unless inner.finite? && outer.finite? && 0_f32 <= inner < outer <= 1_f32
        raise ArgumentError.new("Expected 0 <= inner < outer <= 1")
      end
      new(ModifierKind::Deadzone, inner: inner, outer: outer)
    end

    def self.clamp(min : Float32 = -1_f32, max : Float32 = 1_f32) : self
      raise ArgumentError.new("Expected min <= max") unless min <= max
      new(ModifierKind::Clamp, min: min, max: max)
    end

    def self.curve(points : Array(CurvePoint)) : self
      sorted = points.sort_by(&.x)
      new(ModifierKind::Curve, points: sorted)
    end

    def apply(value : Float32) : Float32
      case @kind
      in .invert?
        -value
      in .scale?
        value * @scale
      in .deadzone?
        mag = value.abs
        return 0_f32 if mag <= @inner
        remapped = ((mag - @inner) / (@outer - @inner)).to_f32.clamp(0_f32, 1_f32)
        value < 0 ? -remapped : remapped
      in .clamp?
        value.clamp(@min, @max)
      in .curve?
        return value if @points.empty?
        sign = value < 0 ? -1_f32 : 1_f32
        x = value.abs
        return (sign * @points.first.y).to_f32 if x <= @points.first.x
        return (sign * @points.last.y).to_f32 if x >= @points.last.x
        (@points.size - 1).times do |idx|
          a = @points[idx]
          b = @points[idx + 1]
          next unless a.x <= x <= b.x
          span = b.x - a.x
          t = span > 0 ? ((x - a.x) / span).to_f32 : 0_f32
          return (sign * (a.y + (b.y - a.y) * t)).to_f32
        end
        value
      end
    end
  end

  # A named, priority-ordered input mapping context (e.g. `:on_foot`, `:vehicle`, `:menu`).
  class MappingContext
    SCHEMA = "garnet-input-context-v1"

    record ButtonBinding,
      controls : Array(Control),
      buffer_ticks : Int32 = 0,
      trigger : Trigger = Trigger.press do
      include JSON::Serializable
    end

    record AxisBinding,
      negative : Array(Control) = [] of Control,
      positive : Array(Control) = [] of Control,
      analog : Array(ActionMap::Source) = [] of ActionMap::Source,
      modifiers : Array(Modifier) = [] of Modifier do
      include JSON::Serializable
    end

    private record Serialized,
      schema : String,
      name : String,
      priority : Int32,
      buttons : Hash(String, ButtonBinding),
      axes : Hash(String, AxisBinding),
      vectors : Hash(String, Tuple(String, String)) do
      include JSON::Serializable
    end

    getter name : String
    getter priority : Int32
    getter buttons = {} of Symbol => ButtonBinding
    getter axes = {} of Symbol => AxisBinding
    getter vectors = {} of Symbol => VectorAxes

    def initialize(name : Symbol | String, @priority : Int32 = 0)
      @name = name.to_s
    end

    def button(name : Symbol, controls : Enumerable(Control), *, buffer_ticks : Int32 = 0,
               trigger : Trigger = Trigger.press) : self
      list = controls.to_a.uniq
      if buffer_ticks < 0 || list.empty? || list.any?(&.kind.axis?)
        raise ArgumentError.new("Expected digital controls and a nonnegative buffer duration")
      end
      @buttons[name] = ButtonBinding.new(list, buffer_ticks, trigger)
      self
    end

    def axis(name : Symbol, *, negative : Enumerable(Control) = [] of Control,
             positive : Enumerable(Control) = [] of Control,
             analog : Enumerable(ActionMap::Source) = [] of ActionMap::Source,
             modifiers : Enumerable(Modifier) = [] of Modifier) : self
      @axes[name] = AxisBinding.new(negative.to_a, positive.to_a, analog.to_a, modifiers.to_a)
      self
    end

    def vector(name : Symbol, x : Symbol, y : Symbol) : self
      @vectors[name] = VectorAxes.new(x, y)
      self
    end

    def to_json(json : JSON::Builder) : Nil
      vecs = {} of String => Tuple(String, String)
      @vectors.each { |k, pair| vecs[k.to_s] = {pair.x.to_s, pair.y.to_s} }
      Serialized.new(
        SCHEMA,
        @name,
        @priority,
        @buttons.transform_keys(&.to_s),
        @axes.transform_keys(&.to_s),
        vecs
      ).to_json(json)
    end

    def self.from_json(input : String | IO, symbols : Hash(String, Symbol)) : self
      data = Serialized.from_json(input)
      raise ArgumentError.new("Unsupported input context schema #{data.schema.inspect}") unless data.schema == SCHEMA
      ctx = new(data.name, data.priority)
      data.buttons.each do |key, binding|
        if sym = symbols[key]?
          ctx.button(sym, binding.controls, buffer_ticks: binding.buffer_ticks, trigger: binding.trigger)
        end
      end
      data.axes.each do |key, binding|
        if sym = symbols[key]?
          ctx.axis(sym, negative: binding.negative, positive: binding.positive,
            analog: binding.analog, modifiers: binding.modifiers)
        end
      end
      data.vectors.each do |key, pair|
        if (sym = symbols[key]?) && (x = symbols[pair[0]]?) && (y = symbols[pair[1]]?)
          ctx.vector(sym, x, y)
        end
      end
      ctx
    end
  end

  # Priority-ordered stack of active `MappingContext`s that composes bindings,
  # evaluates triggers deterministically per tick, and applies axis modifiers.
  class ContextStack
    getter revision = 0
    @contexts = [] of MappingContext
    @trigger_states = {} of Symbol => TriggerState
    @active_triggers = {} of Symbol => Trigger
    @active_modifiers = {} of Symbol => Array(Modifier)
    @chord_symbols = {} of String => Symbol

    def empty? : Bool
      @contexts.empty?
    end

    def push(context : MappingContext) : self
      @contexts.reject! { |existing| existing.name == context.name }
      @contexts << context
      @contexts.sort_by!(&.priority)
      rebuild_metadata
      @revision += 1
      self
    end

    def pop(name : Symbol | String) : MappingContext?
      target = name.to_s
      index = @contexts.index { |ctx| ctx.name == target }
      return unless index
      removed = @contexts.delete_at(index)
      rebuild_metadata
      @revision += 1
      removed
    end

    def active?(name : Symbol | String) : Bool
      target = name.to_s
      @contexts.any? { |ctx| ctx.name == target }
    end

    def active_contexts : Array(MappingContext)
      @contexts.dup
    end

    def clear : Nil
      @contexts.clear
      @trigger_states.clear
      @active_triggers.clear
      @active_modifiers.clear
      @chord_symbols.clear
      @revision += 1
    end

    # Resolves the stack into a flat `ActionMap`, with higher-priority contexts winning.
    def resolve_map : ActionMap
      map = ActionMap.new
      @contexts.each do |ctx|
        ctx.buttons.each { |name, binding| map.button(name, binding.controls, binding.buffer_ticks) }
        ctx.axes.each do |name, binding|
          map.axis(name, negative: binding.negative, positive: binding.positive, analog: binding.analog)
        end
        ctx.vectors.each { |name, pair| map.vector(name, pair.x, pair.y) }
      end
      map.snapshot_defaults
    end

    # Applies the resolved contexts to *actions*.
    def apply(actions : Actions) : Nil
      resolve_map.apply(actions)
    end

    # Evaluates every active action's trigger for the current tick of *actions*.
    def evaluate_triggers(actions : Actions) : Nil
      @active_triggers.each do |name, trigger|
        state = @trigger_states[name] ||= TriggerState.new
        chord_held = false
        if (chord_name = trigger.chord_action) && (chord_sym = @chord_symbols[chord_name]?)
          chord_held = actions.held?(chord_sym)
        end
        state.update(trigger, actions.pressed?(name), actions.held?(name), actions.released?(name), chord_held)
      end
    end

    def triggered?(action : Symbol) : Bool
      @trigger_states[action]?.try(&.triggered?) || false
    end

    # Reads axis *name* from *actions* and runs the active context's modifier stack.
    def axis(actions : Actions, name : Symbol) : Float32
      value = actions.axis(name)
      if mods = @active_modifiers[name]?
        mods.each { |mod| value = mod.apply(value) }
      end
      value
    end

    private def rebuild_metadata : Nil
      @active_triggers.clear
      @active_modifiers.clear
      @chord_symbols.clear
      @contexts.each do |ctx|
        ctx.buttons.each do |name, binding|
          @active_triggers[name] = binding.trigger
          @chord_symbols[name.to_s] = name
        end
        ctx.axes.each do |name, binding|
          @active_modifiers[name] = binding.modifiers
        end
      end
    end
  end

  # One keyframe of a gamepad haptic rumble envelope (`low` and `high` in `0..1`).
  record HapticKey, time : Float32, low : Float32, high : Float32 do
    include JSON::Serializable
  end

  # Data-defined gamepad vibration envelope (`.haptic.json`).
  struct HapticPattern
    include JSON::Serializable

    SCHEMA = "garnet-haptic-v1"

    getter schema : String = SCHEMA
    getter name : String
    getter duration : Float32
    getter keys : Array(HapticKey)

    def initialize(@name : String, @duration : Float32, keys : Array(HapticKey), @schema : String = SCHEMA)
      raise ArgumentError.new("Unsupported haptic schema #{@schema.inspect}") unless @schema == SCHEMA
      raise ArgumentError.new("Duration must be positive") unless @duration.finite? && @duration > 0
      @keys = keys.sort_by(&.time)
    end

    def self.constant(name : String, low : Float32, high : Float32, duration : Float32) : self
      l = low.clamp(0_f32, 1_f32)
      h = high.clamp(0_f32, 1_f32)
      new(name, duration, [HapticKey.new(0_f32, l, h), HapticKey.new(duration, l, h)])
    end

    # Evaluates `{low_motor, high_motor}` at *time* seconds.
    def sample(time : Float32) : Tuple(Float32, Float32)
      return {0_f32, 0_f32} if @keys.empty? || time < 0 || time > @duration
      return {@keys.first.low.clamp(0_f32, 1_f32), @keys.first.high.clamp(0_f32, 1_f32)} if time <= @keys.first.time
      return {@keys.last.low.clamp(0_f32, 1_f32), @keys.last.high.clamp(0_f32, 1_f32)} if time >= @keys.last.time
      (@keys.size - 1).times do |idx|
        a = @keys[idx]
        b = @keys[idx + 1]
        next unless a.time <= time <= b.time
        span = b.time - a.time
        t = span > 0 ? (time - a.time) / span : 0_f32
        low = (a.low + (b.low - a.low) * t).clamp(0_f32, 1_f32)
        high = (a.high + (b.high - a.high) * t).clamp(0_f32, 1_f32)
        return {low, high}
      end
      {0_f32, 0_f32}
    end
  end

  # Active dual-motor rumble intensities for one gamepad (`0..1`).
  record RumbleMotor, low : Float32 = 0_f32, high : Float32 = 0_f32

  # Manages active `HapticPattern` envelopes across gamepads, mixing overlapping effects by max intensity.
  class HapticMixer
    private class Playback
      getter gamepad : Int32
      getter pattern : HapticPattern
      property elapsed : Float32 = 0_f32

      def initialize(@gamepad : Int32, @pattern : HapticPattern)
      end

      def finished? : Bool
        @elapsed >= @pattern.duration
      end
    end

    @active = [] of Playback

    def play(gamepad : Int32, pattern : HapticPattern) : Nil
      @active << Playback.new(gamepad, pattern)
    end

    def rumble(gamepad : Int32, low : Float32, high : Float32, duration : Float32) : Nil
      play(gamepad, HapticPattern.constant("rumble", low, high, duration))
    end

    def stop(gamepad : Int32) : Nil
      @active.reject! { |item| item.gamepad == gamepad }
    end

    def stop_all : Nil
      @active.clear
    end

    def tick(dt : Float32) : Nil
      raise ArgumentError.new("dt must be nonnegative") unless dt.finite? && dt >= 0
      @active.each { |item| item.elapsed += dt }
      @active.reject!(&.finished?)
    end

    def motor_speeds(gamepad : Int32) : RumbleMotor
      low = 0_f32
      high = 0_f32
      @active.each do |item|
        next unless item.gamepad == gamepad
        l, h = item.pattern.sample(item.elapsed)
        low = l if l > low
        high = h if h > high
      end
      RumbleMotor.new(low, high)
    end
  end

  # Controller family used for UI input prompt glyph lookup.
  enum DeviceKind
    KeyboardMouse
    Xbox
    PlayStation
    Nintendo
    GenericGamepad
    Touch

    # Detects the controller family from hardware USB vendor/product IDs and/or
    # the OS-reported controller name.
    def self.detect(name : String, vendor_id : UInt16 = 0_u16, product_id : UInt16 = 0_u16) : self
      _ = product_id
      if detected = detect_vendor(vendor_id)
        return detected
      end
      lower = name.downcase
      return PlayStation if lower == "wireless controller" || {"dualsense", "dualshock", "playstation", "ps5", "ps4", "ps3"}.any? { |tag| lower.includes?(tag) }
      return Nintendo if {"nintendo", "switch", "joy-con", "joycon", "pro controller", "snes"}.any? { |tag| lower.includes?(tag) }
      return Xbox if {"xbox", "xinput", "x-box", "steam"}.any? { |tag| lower.includes?(tag) }
      GenericGamepad
    end

    private def self.detect_vendor(vendor_id : UInt16) : self?
      case vendor_id
      when 0x054C_u16 then PlayStation # Sony
      when 0x057E_u16 then Nintendo    # Nintendo
      when 0x045E_u16 then Xbox        # Microsoft
      when 0x28DE_u16 then Xbox        # Valve Steam Deck / Controller
      end
    end
  end

  # Maps controls and actions to platform-specific UI prompt glyph IDs.
  class Glyphs
    @overrides = {} of Tuple(DeviceKind, ControlKind, Int32) => String

    def register(device : DeviceKind, control : Control, glyph_id : String) : self
      @overrides[{device, control.kind, control.id}] = glyph_id
      self
    end

    def for(control : Control, device : DeviceKind) : String
      if custom = @overrides[{device, control.kind, control.id}]?
        return custom
      end
      Glyphs.default_glyph(control, device)
    end

    # Picks the first bound control of *action* matching *device* and returns its glyph ID.
    def for_action(map : ActionMap, action : Symbol, device : DeviceKind) : String?
      controls = map.controls(action)
      want_keyboard = device.keyboard_mouse?
      matched = controls.find do |control|
        is_kb = control.kind.key? || control.kind.mouse_button?
        want_keyboard ? is_kb : !is_kb
      end
      matched ||= controls.first?
      matched ? self.for(matched, device) : nil
    end

    def self.default_glyph(control : Control, device : DeviceKind) : String
      case control.kind
      in .key?
        key = Key.from_value?(control.id)
        "key.#{key ? key.to_s.underscore : control.id}"
      in .mouse_button?
        "mouse.button_#{control.id}"
      in .button?
        button_glyph(control.id, device)
      in .axis?
        axis = GamepadAxis.from_value?(control.id)
        "#{device_prefix(device)}.axis_#{axis ? axis.to_s.underscore : control.id}"
      end
    end

    private def self.device_prefix(device : DeviceKind) : String
      device.keyboard_mouse? ? "gamepad" : device.to_s.underscore
    end

    private def self.button_glyph(id : Int32, device : DeviceKind) : String
      button = GamepadButton.from_value?(id)
      fallback = button ? button.to_s.underscore : "button_#{id}"
      face = case device
             in .play_station? then playstation_face(button) || fallback
             in .nintendo?     then nintendo_face(button) || fallback
             in .xbox?, .generic_gamepad?, .keyboard_mouse?, .touch?
               fallback
             end
      "#{device_prefix(device)}.#{face}"
    end

    private def self.playstation_face(button : GamepadButton?) : String?
      return unless button
      case button
      when .a? then "cross"
      when .b? then "circle"
      when .x? then "square"
      when .y? then "triangle"
      end
    end

    private def self.nintendo_face(button : GamepadButton?) : String?
      return unless button
      case button
      when .a? then "b"
      when .b? then "a"
      when .x? then "y"
      when .y? then "x"
      end
    end
  end
end
