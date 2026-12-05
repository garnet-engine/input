require "set"
require "json"
require "garnet-math/vec"

module Garnet::Input
  # The kind of host control a `Control` names.
  enum ControlKind
    # A keyboard key; the id is a `Key` value.
    Key
    # A gamepad button; the id is a `GamepadButton` value.
    Button
    # An analog axis; the id is a `GamepadAxis` value for gamepads.
    Axis
    # A mouse button; the id is a `MouseButton` value.
    MouseButton
  end

  # Identifies one physical control: its kind, id and device.
  record Control, kind : ControlKind, id : Int32, device : Int32 = 0 do
    include JSON::Serializable
  end

  enum Transition
    Press
    Repeat
    Release
  end

  # Give UI first claim while guaranteeing gameplay sees releases for its keys.
  class DigitalRoute(T)
    @forwarded = Set(T).new

    def forward?(control : T, transition : Transition, &ui_handles : -> Bool) : Bool
      return @forwarded.delete(control) if transition.release?
      return false if ui_handles.call
      @forwarded.add(control) if transition.press?
      @forwarded.includes?(control)
    end

    def cancel : Array(T)
      pending = @forwarded.to_a
      @forwarded.clear
      pending
    end
  end

  struct Analog
    getter control : Control, scale : Float32, deadzone : Float32

    def initialize(@control, @scale = 1_f32, @deadzone = 0_f32)
      unless control.kind.axis? && scale.finite? && 0 <= deadzone < 1
        raise ArgumentError.new("Expected an analog axis, finite scale and dead zone in 0...1")
      end
    end

    def value(raw : Float32) : Float32
      magnitude = {(raw.abs - deadzone) / (1_f32 - deadzone), 0_f32}.max
      ((raw < 0 ? -magnitude : magnitude) * scale).to_f32
    end
  end

  # Physical presses that `Actions#consume?` took, shared by every action map
  # that one `Input::Plugin` feeds (or private to a standalone `Actions`).
  #
  # A consumed press blocks every other action that the same press of the
  # same key or button (matched by kind and id, on any device) activated.
  # A later press of that key is not blocked.
  class PressLedger
    # Ticks counted so far; presses are identified by key and tick.
    getter tick = 0_u64
    @consumed = {} of Tuple(ControlKind, Int32) => Tuple(UInt64, UInt64, Symbol)

    # Starts a tick. Call once before ticking the maps that share this ledger.
    def begin_tick : Nil
      @tick += 1
    end

    protected def consume(control : Control, stamp : UInt64, owner : UInt64, action : Symbol) : Nil
      @consumed[{control.kind, control.id}] = {stamp, owner, action}
    end

    protected def blocked?(control : Control, stamp : UInt64, owner : UInt64, action : Symbol) : Bool
      entry = @consumed[{control.kind, control.id}]? || return false
      entry[0] == stamp && {entry[1], entry[2]} != {owner, action}
    end
  end

  # Read once per simulation tick. Host callbacks collect transitions between ticks.
  class Actions
    private record Digital, controls : Array(Control), buffer_ticks : Int32
    private record Axis, negative : Array(Control), positive : Array(Control), analog : Array(Analog)

    @buttons = Set(Control).new
    @pending = [] of Tuple(Control, Bool)
    @analog = {} of Control => Float32
    @sampled_analog = {} of Control => Float32
    @digital = {} of Symbol => Digital
    @axes = {} of Symbol => Axis
    @by_control = Hash(Control, Array(Symbol)).new { |hash, control| hash[control] = [] of Symbol }
    @pressed = Set(Symbol).new
    @released = Set(Symbol).new
    @buffered = {} of Symbol => UInt64
    @tick = 0_u64
    # The control and ledger tick of the press that last activated each
    # action (absent for `#press`).
    @sources = {} of Symbol => Tuple(Control, UInt64)
    @synthetic = Set(Symbol).new
    @synthetic_held = Set(Symbol).new
    @own_ledger = true

    # Consumed presses, shared with the other maps of an `Input::Plugin`.
    getter ledger = PressLedger.new

    # Shares *ledger* with other maps, so a press consumed in one blocks
    # actions on the same key in all of them. `Input::Plugin` links its maps.
    def ledger=(ledger : PressLedger) : PressLedger
      @own_ledger = false
      @ledger = ledger
    end

    def bind(name : Symbol, controls : Enumerable(Control), buffer_ticks : Int32 = 0) : Nil
      keys = controls.to_a.uniq
      if buffer_ticks < 0 || keys.empty? || keys.any?(&.kind.axis?)
        raise ArgumentError.new("Expected digital controls and a nonnegative buffer duration")
      end
      if previous = @digital[name]?
        previous.controls.each do |control|
          names = @by_control[control]
          names.delete(name)
          @by_control.delete(control) if names.empty?
        end
      end
      @pressed.delete(name)
      @released.delete(name)
      @buffered.delete(name)
      @sources.delete(name)
      @digital[name] = Digital.new(keys, buffer_ticks)
      keys.each { |key| @by_control[key] << name }
    end

    def bind_axis(name : Symbol, *, negative : Enumerable(Control) = [] of Control,
                  positive : Enumerable(Control) = [] of Control, analog : Enumerable(Analog) = [] of Analog) : Nil
      lows, highs = negative.to_a.dup, positive.to_a.dup
      raise ArgumentError.new("Digital axis inputs must be buttons or keys") if lows.any?(&.kind.axis?) || highs.any?(&.kind.axis?)
      @axes[name] = Axis.new(lows, highs, analog.to_a.dup)
    end

    def button(control : Control, down : Bool) : Nil
      raise ArgumentError.new("Expected a key or button") if control.kind.axis?
      @pending << {control, down}
    end

    def button(control : Control, transition : Transition) : Nil
      button(control, transition.press?) unless transition.repeat?
    end

    def analog(control : Control, value : Float32) : Nil
      raise ArgumentError.new("Expected an analog axis and a finite value") unless control.kind.axis? && value.finite?
      @analog[control] = value.clamp(-1_f32, 1_f32)
    end

    # Removes a source when its host device stops reporting samples.
    def clear_axis(control : Control) : Nil
      @analog.delete(control)
    end

    def release_device(device : Int32) : Nil
      controls = @buttons.to_a + @pending.map(&.[0])
      controls.uniq.each { |control| @pending << {control, false} if control.device == device }
      @analog.reject! { |control, _| control.device == device }
    end

    def reset : Nil
      @pending.clear
      @buttons.each { |control| @pending << {control, false} }
      @analog.clear
      @buffered.clear
      @synthetic.clear
    end

    # Presses digital *action* for the next tick, as if a bound control went
    # down and came back up a tick later: `pressed?` and `consume?` see it
    # and `held?` is true for that tick. Use it to let on-screen buttons
    # drive gameplay actions:
    #
    # ```
    # button[UI::Interactive].state.on(:click) { |event| event.world.resource(Input::Actions).press(:pulse) }
    # ```
    #
    # Raises `ArgumentError` for an unknown action.
    def press(action : Symbol) : Nil
      raise ArgumentError.new("Unknown action #{action}") unless @digital.has_key?(action)
      @synthetic.add(action)
    end

    def tick : Nil
      @tick += 1
      @ledger.begin_tick if @own_ledger
      @pressed.clear
      @released.clear
      @buffered.reject! { |_, expires| expires < @tick }
      ended, @synthetic_held = @synthetic_held, Set(Symbol).new
      ended.each { |name| @released.add(name) unless held?(name) }
      @pending.each do |control, down|
        next if @buttons.includes?(control) == down
        names = @by_control[control]? || [] of Symbol
        previous = names.map { |name| held?(name) }
        if down
          @buttons.add(control)
        else
          @buttons.delete(control)
        end
        names.each_with_index do |name, index|
          active = held?(name)
          next if active == previous[index]
          if active
            @pressed.add(name)
            @sources[name] = {control, @ledger.tick}
            @buffered[name] = @tick + @digital[name].buffer_ticks.to_u64
          else
            @released.add(name)
          end
        end
      end
      @pending.clear
      @synthetic.each do |name|
        next unless binding = @digital[name]?
        unless held?(name)
          @pressed.add(name)
          @released.delete(name)
          @sources.delete(name)
          @buffered[name] = @tick + binding.buffer_ticks.to_u64
        end
        @synthetic_held.add(name)
      end
      @synthetic.clear
      @sampled_analog = @analog.dup
    end

    # Captures pending digital transitions and analog values, then advances the input tick.
    def record_tick : Tick
      snapshot = Tick.new(@pending, @analog)
      tick
      snapshot
    end

    # Use an Actions instance with the same bindings and initial state as the recording.
    def replay(snapshot : Tick) : Nil
      @pending = snapshot.buttons
      @analog = snapshot.analog
      tick
    end

    # Reports whether *action* became held this tick, unless another action
    # consumed the same key press (see `#consume?`).
    def pressed?(action : Symbol) : Bool
      @pressed.includes?(action) && !blocked?(action)
    end

    def released?(action : Symbol) : Bool
      @released.includes?(action)
    end

    def held?(action : Symbol) : Bool
      return true if @synthetic_held.includes?(action)
      @digital[action]?.try { |binding| binding.controls.any? { |control| @buttons.includes?(control) } } || false
    end

    # Takes a newly pressed or buffered *action* once, reporting whether there
    # was one.
    #
    # Consuming also takes the physical press for every other action bound to
    # the same key or button, in this map and in the maps sharing its
    # `#ledger` (all of `Input::Plugin`'s): for that press, their `pressed?`
    # and `consume?` (including buffered presses) are false. So when Escape is both `:cancel`
    # and `:pause`, `consume?(:cancel)` closing a menu stops the same press
    # from pausing again. `released?` and `held?` are unaffected.
    def consume?(action : Symbol) : Bool
      return false unless @buffered.has_key?(action)
      @buffered.delete(action)
      return false if blocked?(action)
      if source = @sources[action]?
        @ledger.consume(source[0], source[1], object_id, action)
      end
      true
    end

    private def blocked?(action : Symbol) : Bool
      source = @sources[action]? || return false
      @ledger.blocked?(source[0], source[1], object_id, action)
    end

    def axis(name : Symbol) : Float32
      binding = @axes[name]? || return 0_f32
      low = binding.negative.any? { |control| @buttons.includes?(control) }
      high = binding.positive.any? { |control| @buttons.includes?(control) }
      return (high ? 1_f32 : 0_f32) - (low ? 1_f32 : 0_f32) if low || high
      binding.analog.sum(0_f32) { |source| source.value(@sampled_analog.fetch(source.control, 0_f32)) }.clamp(-1_f32, 1_f32)
    end

    def axes(x_name : Symbol, y_name : Symbol) : Tuple(Float32, Float32)
      x, y = axis(x_name), axis(y_name)
      length = ::Math.sqrt(x*x + y*y)
      length > 1 ? {x / length, y / length} : {x, y}
    end

    # Returns the axes *x_name* and *y_name* as a vector, with its length
    # capped at one. The `Garnet::Math::Vec2` form of `#axes`.
    def vec2(x_name : Symbol, y_name : Symbol) : Garnet::Math::Vec2
      x, y = axes(x_name, y_name)
      Garnet::Math::Vec2.new(x, y)
    end
  end
end

require "./garnet-input/haptics"
require "./garnet-input/pointer"
require "./garnet-input/gamepads"
require "./garnet-input/keys"
require "./garnet-input/devices"
require "./garnet-input/action_map"
require "./garnet-input/contexts"
require "./garnet-input/controllers"
require "./garnet-input/tape"
require "./garnet-input/plugin"
require "./garnet-input/touch"
require "./garnet-input/touch_controls"
require "./garnet-input/tilt"
