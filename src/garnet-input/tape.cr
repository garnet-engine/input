require "json"

module Garnet::Input
  # Host input consumed by one tick of a tape.
  #
  # *buttons* are digital transitions in arrival order: gamepad buttons, and
  # for `Actions#record_tick` (and version 1 tapes) keys and mouse buttons.
  # *analog* holds every axis sample present this tick; a gamepad whose axes
  # are absent is disconnected. *events* are raw keyboard, pointer, scroll,
  # text, touch and focus events in arrival order, as `Devices#record`
  # captures them. A `MouseButtonEvent` or `ScrollEvent` carries the pointer
  # position it happened at, or NaN when the pointer position is unknown.
  # Pointer events keep their `PointerInfo` (pen pressure and tilt).
  #
  # *haptics* are the rumble requests gameplay made during the tick's frame
  # (see `Devices#recording`). They are output, kept so specs can compare
  # runs; a replay ignores them.
  class Tick
    def initialize(buttons : Array(Tuple(Control, Bool)), analog : Hash(Control, Float32), events : Enumerable(Event) = [] of Event,
                   haptics : Enumerable(HapticRequest) = [] of HapticRequest)
      unless buttons.none? { |control, _| control.kind.axis? } &&
             analog.all? { |control, sample| control.kind.axis? && -1_f32 <= sample <= 1_f32 }
        raise ArgumentError.new("Invalid recorded control or axis sample")
      end
      @buttons = buttons.dup
      @analog = analog.dup
      @events = events.to_a.dup
      @events.each { |event| raise ArgumentError.new("Invalid recorded event #{event}") unless Tick.valid?(event) }
      @haptics = haptics.to_a.dup
    end

    # Rumble requests made during this tick's frame, in order.
    def haptics : Array(HapticRequest)
      @haptics.dup
    end

    # Returns a copy with *requests* appended to `#haptics`.
    def with_haptics(requests : Enumerable(HapticRequest)) : Tick
      Tick.new(@buttons, @analog, @events, @haptics + requests.to_a)
    end

    def buttons : Array(Tuple(Control, Bool))
      @buttons.dup
    end

    def analog : Hash(Control, Float32)
      @analog.dup
    end

    # Raw events of this tick, in arrival order.
    def events : Array(Event)
      @events.dup
    end

    protected def self.valid?(event : Event) : Bool
      case event
      in KeyEvent         then true
      in MouseButtonEvent then position?(event.x, event.y) && event.pointer.valid?
      in MouseMoveEvent   then event.x.finite? && event.y.finite? && event.pointer.valid?
      in ScrollEvent      then event.dx.finite? && event.dy.finite? && position?(event.x, event.y)
      in TextEvent        then true
      in TouchEvent       then event.x.finite? && event.y.finite? && event.pointer.valid?
      in FocusEvent       then true
      end
    end

    private def self.position?(x : Float32, y : Float32) : Bool
      (x.finite? && y.finite?) || (x.nan? && y.nan?)
    end
  end

  # A sequence of `Tick`s, one per frame, for `Devices#replay` and
  # `Actions#replay`.
  #
  # `#to_json` writes version 2: only frames with input are stored, and each
  # stores only the axes that changed since the previous frame, so a long
  # recording with a connected pad stays small. A pointer event that is not a
  # plain mouse (or plain touch) ends with an object holding its
  # `PointerInfo`, and a frame's rumble requests are under `"haptics"`.
  # `.from_json` reads versions 1 and 2.
  class Tape
    include Indexable(Tick)

    VERSION = 2

    private record FrameData, buttons : Array(Tuple(Control, Bool)), analog : Array(Tuple(Control, Float32)) do
      include JSON::Serializable
    end

    private record Document, version : Int32, ticks : Array(FrameData) do
      include JSON::Serializable
    end

    def initialize(ticks : Enumerable(Tick))
      @ticks = ticks.to_a.dup
    end

    # Builds a scripted tape, one tick per frame. See `TapeBuilder`.
    def self.build(& : TapeBuilder ->) : Tape
      builder = TapeBuilder.new
      yield builder
      builder.tape
    end

    def self.from_json(input : IO | String) : self
      text = input.is_a?(IO) ? input.gets_to_end : input
      any = JSON.parse(text)
      case any["version"]?.try(&.as_i?)
      when 1
        document = Document.from_json(text)
        new(document.ticks.map { |frame| Tick.new(frame.buttons, frame.analog.to_h) })
      when 2
        read_v2(any)
      else
        raise ArgumentError.new("Unsupported input tape version")
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "version", VERSION
        json.field "frames", @ticks.size
        json.field "changes" do
          json.array do
            previous = {} of Control => Float32
            @ticks.each_with_index do |tick, index|
              analog = tick.analog
              changed = analog.select { |control, value| previous[control]? != value }
              cleared = previous.keys.reject { |control| analog.has_key?(control) }
              buttons = tick.buttons
              events = tick.events
              haptics = tick.haptics
              previous = analog
              next if changed.empty? && cleared.empty? && buttons.empty? && events.empty? && haptics.empty?
              json.object do
                json.field "at", index
                unless buttons.empty?
                  json.field "buttons" do
                    json.array do
                      buttons.each do |(control, down)|
                        json.array { json.number control.kind.value; json.number control.id; json.number control.device; json.bool down }
                      end
                    end
                  end
                end
                unless changed.empty?
                  json.field "analog" do
                    json.array do
                      changed.each do |control, value|
                        json.array { json.number control.device; json.number control.id; json.number value }
                      end
                    end
                  end
                end
                unless cleared.empty?
                  json.field "cleared" do
                    json.array { cleared.each { |control| json.array { json.number control.device; json.number control.id } } }
                  end
                end
                json.field("events") { json.array { events.each { |event| Tape.write_event(json, event) } } } unless events.empty?
                unless haptics.empty?
                  json.field "haptics" do
                    json.array do
                      haptics.each do |request|
                        rumble = request.rumble
                        json.array do
                          json.number request.device
                          json.number rumble.low; json.number rumble.high
                          json.number rumble.left_trigger; json.number rumble.right_trigger
                          json.number rumble.duration.total_seconds
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    def size : Int32
      @ticks.size
    end

    # Every recorded rumble request with the index of the tick it was made
    # in, in order.
    def haptics : Array(Tuple(Int32, HapticRequest))
      list = [] of Tuple(Int32, HapticRequest)
      @ticks.each_with_index { |tick, index| tick.haptics.each { |request| list << {index, request} } }
      list
    end

    def unsafe_fetch(index : Int) : Tick
      @ticks.unsafe_fetch(index)
    end

    private def self.read_v2(any : JSON::Any) : self
      frames = any["frames"].as_i
      raise ArgumentError.new("Invalid input tape frame count") if frames < 0
      changes = {} of Int32 => JSON::Any
      any["changes"].as_a.each do |change|
        at = change["at"].as_i
        raise ArgumentError.new("Invalid input tape frame #{at}") unless 0 <= at < frames && !changes.has_key?(at)
        changes[at] = change
      end
      analog = {} of Control => Float32
      ticks = Array(Tick).new(frames) do |index|
        buttons = [] of Tuple(Control, Bool)
        events = [] of Event
        haptics = [] of HapticRequest
        if change = changes[index]?
          change["buttons"]?.try &.as_a.each do |entry|
            kind = ControlKind.from_value?(entry[0].as_i) || raise ArgumentError.new("Invalid control kind")
            buttons << {Control.new(kind, entry[1].as_i, entry[2].as_i), entry[3].as_bool}
          end
          change["cleared"]?.try &.as_a.each { |entry| analog.delete(Control.new(:axis, entry[1].as_i, entry[0].as_i)) }
          change["analog"]?.try &.as_a.each do |entry|
            analog[Control.new(:axis, entry[1].as_i, entry[0].as_i)] = number(entry[2])
          end
          change["events"]?.try &.as_a.each { |entry| events << read_event(entry) }
          change["haptics"]?.try &.as_a.each do |entry|
            list = entry.as_a
            rumble = Rumble.clamped(number(list[1]), number(list[2]), (list[5].as_f? || list[5].as_i64.to_f64).seconds,
              number(list[3]), number(list[4]))
            haptics << HapticRequest.new(list[0].as_i, rumble)
          end
        end
        Tick.new(buttons, analog, events, haptics)
      end
      new(ticks)
    end

    protected def self.write_event(json : JSON::Builder, event : Event) : Nil
      json.array do
        case event
        in KeyEvent
          json.string "key"; json.number event.key.value; json.number event.transition.value; json.number event.modifiers.value
        in MouseButtonEvent
          json.string "button"; json.number event.button.value; json.number event.transition.value; json.number event.modifiers.value
          unless event.x.nan?
            json.number event.x; json.number event.y
          end
          write_pointer(json, event.pointer, PointerInfo::MOUSE)
        in MouseMoveEvent
          json.string "move"; json.number event.x; json.number event.y
          write_pointer(json, event.pointer, PointerInfo::MOUSE)
        in ScrollEvent
          json.string "scroll"; json.number event.dx; json.number event.dy
          unless event.x.nan?
            json.number event.x; json.number event.y
          end
        in TextEvent
          json.string(event.preedit ? "preedit" : "text"); json.string event.text
        in TouchEvent
          json.string "touch"; json.number event.id.to_i64!; json.number event.phase.value; json.number event.x; json.number event.y
          write_pointer(json, event.pointer, PointerInfo::TOUCH)
        in FocusEvent
          json.string "focus"; json.bool event.focused
        end
      end
    end

    # Writes *pointer* as a trailing object unless it is the plain *default*
    # (a mouse, whose pressure the replay recomputes, or a touch).
    private def self.write_pointer(json : JSON::Builder, pointer : PointerInfo, default : PointerInfo) : Nil
      return if pointer.type == default.type && pointer.tilt_x == 0 && pointer.tilt_y == 0 && pointer.in_range &&
                (default.type.mouse? || pointer.pressure == default.pressure)
      json.object do
        json.field "type", pointer.type.value
        json.field "pressure", pointer.pressure
        json.field "tilt", {pointer.tilt_x, pointer.tilt_y}
        json.field "in_range", pointer.in_range
      end
    end

    private def self.read_pointer(list : Array(JSON::Any), default : PointerInfo) : PointerInfo
      object = list.last.as_h? || return default
      type = PointerType.from_value?(object["type"].as_i) || raise ArgumentError.new("Invalid pointer type")
      tilt = object["tilt"]?.try(&.as_a) || [JSON::Any.new(0_i64), JSON::Any.new(0_i64)]
      PointerInfo.new(type, number(object["pressure"]), number(tilt[0]), number(tilt[1]),
        object["in_range"]?.try(&.as_bool) != false).clamped
    end

    private def self.read_event(entry : JSON::Any) : Event
      list = entry.as_a
      nan = Float32::NAN
      pointer_fields = list.last.as_h? ? list.size - 1 : list.size
      case list[0].as_s
      when "key"
        KeyEvent.new(Key.from_value?(list[1].as_i) || Key::Unknown, transition(list[2]), Modifiers.new(list[3].as_i))
      when "button"
        button = MouseButton.from_value?(list[1].as_i) || raise ArgumentError.new("Invalid mouse button")
        x, y = pointer_fields > 5 ? {number(list[4]), number(list[5])} : {nan, nan}
        MouseButtonEvent.new(button, transition(list[2]), x, y, Modifiers.new(list[3].as_i), read_pointer(list, PointerInfo::MOUSE))
      when "move"
        MouseMoveEvent.new(number(list[1]), number(list[2]), 0_f32, 0_f32, read_pointer(list, PointerInfo::MOUSE))
      when "scroll"
        x, y = list.size > 4 ? {number(list[3]), number(list[4])} : {nan, nan}
        ScrollEvent.new(number(list[1]), number(list[2]), x, y)
      when "preedit"
        TextEvent.new(list[1].as_s, preedit: true)
      when "text"
        TextEvent.new(list[1].as_s)
      when "touch"
        phase = TouchPhase.from_value?(list[2].as_i) || raise ArgumentError.new("Invalid touch phase")
        TouchEvent.new(list[1].as_i64.to_u64!, phase, number(list[3]), number(list[4]), read_pointer(list, PointerInfo::TOUCH))
      when "focus"
        FocusEvent.new(list[1].as_bool)
      else
        raise ArgumentError.new("Unknown input tape event #{list[0]}")
      end
    end

    private def self.transition(value : JSON::Any) : Transition
      Transition.from_value?(value.as_i) || raise ArgumentError.new("Invalid transition")
    end

    private def self.number(value : JSON::Any) : Float32
      (value.as_f? || value.as_i64.to_f64).to_f32
    end
  end

  # Writes scripted input frame by frame for `Devices#replay`.
  #
  # Each call adds input to the current frame; `#wait` ends it. Input reaches
  # the world exactly as live host input would, so the UI claims what it
  # would claim live.
  #
  # ```
  # tape = Garnet::Input::Tape.build do |script|
  #   script.press(Garnet::Input::Key::Right)
  #   script.wait(30)
  #   script.release(Garnet::Input::Key::Right)
  #   script.click(120, 48) # a left click at a logical position
  #   script.text("4815")   # typed text, as after IME processing
  #   script.touch(1, :begin, 40, 300).wait.touch(1, :end, 90, 300)
  #   script.analog(0, move_x: 0.5) # what gameplay reads, past the dead zone
  #   script.wait(10)
  # end
  # ```
  class TapeBuilder
    @ticks = [] of Tick
    @buttons = [] of Tuple(Control, Bool)
    @events = [] of Event
    @pads = {} of Int32 => StaticArray(Float32, 6)

    # Presses *key* in the current frame.
    def press(key : Key, modifiers : Modifiers = Modifiers::None) : self
      @events << KeyEvent.new(key, :press, modifiers)
      self
    end

    # Releases *key* in the current frame.
    def release(key : Key, modifiers : Modifiers = Modifiers::None) : self
      @events << KeyEvent.new(key, :release, modifiers)
      self
    end

    # Presses then, *frames* later, releases *key*.
    def tap(key : Key, frames : Int32 = 1, modifiers : Modifiers = Modifiers::None) : self
      press(key, modifiers)
      wait(frames)
      release(key, modifiers)
    end

    # Types *text* in the current frame, as the host reports it after
    # keyboard layout and IME processing.
    def text(text : String | Char) : self
      @events << TextEvent.new(text.to_s)
      self
    end

    # Moves the pointer to logical *x*, *y* in the current frame, as the
    # device *info* describes (a mouse by default).
    def pointer(x : Number, y : Number, info : PointerInfo = PointerInfo::MOUSE) : self
      @events << MouseMoveEvent.new(x.to_f32, y.to_f32, 0_f32, 0_f32, info.clamped)
      self
    end

    # Moves a pen to *x*, *y*: hovering at *pressure* 0, or drawing while
    # it is down (see `#pen_down`). Tilts are in degrees (see `PointerInfo`).
    def pen(x : Number, y : Number, pressure : Number = 0, *, tilt_x : Number = 0, tilt_y : Number = 0,
            eraser : Bool = false, in_range : Bool = true) : self
      pointer(x, y, PointerInfo.pen(pressure, tilt_x, tilt_y, eraser: eraser, in_range: in_range))
    end

    # Touches a pen down at *x*, *y* with *pressure*: it moves there, then
    # presses `MouseButton::Left`, as a tablet does.
    def pen_down(x : Number, y : Number, pressure : Number = 1, *, tilt_x : Number = 0, tilt_y : Number = 0,
                 eraser : Bool = false) : self
      info = PointerInfo.pen(pressure, tilt_x, tilt_y, eraser: eraser)
      pointer(x, y, info)
      @events << MouseButtonEvent.new(MouseButton::Left, :press, x.to_f32, y.to_f32, pointer: info)
      self
    end

    # Lifts a pen at *x*, *y*, releasing `MouseButton::Left` with pressure 0.
    def pen_up(x : Number, y : Number, *, tilt_x : Number = 0, tilt_y : Number = 0, eraser : Bool = false) : self
      info = PointerInfo.pen(0, tilt_x, tilt_y, eraser: eraser)
      pointer(x, y, info)
      @events << MouseButtonEvent.new(MouseButton::Left, :release, x.to_f32, y.to_f32, pointer: info)
      self
    end

    # Presses or releases a mouse *button*, at *x*, *y* when given (moving the
    # pointer there first) or else at the current pointer position.
    def mouse(button : MouseButton, down : Bool, x : Number? = nil, y : Number? = nil,
              modifiers : Modifiers = Modifiers::None) : self
      pointer(x, y) if x && y
      transition = down ? Transition::Press : Transition::Release
      @events << MouseButtonEvent.new(button, transition, x.try(&.to_f32) || Float32::NAN, y.try(&.to_f32) || Float32::NAN, modifiers)
      self
    end

    # Moves to *x*, *y* and presses *button* there, then releases it *frames*
    # later.
    def click(x : Number, y : Number, button : MouseButton = MouseButton::Left, frames : Int32 = 1,
              modifiers : Modifiers = Modifiers::None) : self
      mouse(button, true, x, y, modifiers)
      wait(frames)
      mouse(button, false, x, y, modifiers)
    end

    # Scrolls *dx*, *dy* lines (positive *dy* scrolls up), at *x*, *y* when
    # given or else at the current pointer position.
    def scroll(dx : Number, dy : Number, x : Number? = nil, y : Number? = nil) : self
      pointer(x, y) if x && y
      @events << ScrollEvent.new(dx.to_f32, dy.to_f32, x.try(&.to_f32) || Float32::NAN, y.try(&.to_f32) || Float32::NAN)
      self
    end

    # Adds a touch transition for contact *id* at logical *x*, *y*. Pass
    # *info* for a stylus or a force-sensing screen.
    def touch(id : Int, phase : TouchPhase, x : Number, y : Number, info : PointerInfo = PointerInfo::TOUCH) : self
      @events << TouchEvent.new(id.to_u64, phase, x.to_f32, y.to_f32, info.clamped)
      self
    end

    # Reports a host focus change in the current frame. A replay starts focused.
    def focus(focused : Bool) : self
      @events << FocusEvent.new(focused)
      self
    end

    # Presses or releases *button* on virtual gamepad *device*, connecting it.
    def button(button : GamepadButton, down : Bool, device : Int32 = 0) : self
      @pads[device] ||= GamepadSample::NEUTRAL.axes
      @buttons << {Control.new(:button, button.value, device), down}
      self
    end

    # Sets the raw stick positions of virtual gamepad *device* from this frame
    # on, connecting it. Stick Y grows downward, like a host sample. Gameplay
    # reads them after `Gamepad`'s radial dead zone (see `#analog`).
    def stick(device : Int32 = 0, *, move_x : Number? = nil, move_y : Number? = nil,
              look_x : Number? = nil, look_y : Number? = nil) : self
      axes = @pads[device]? || GamepadSample::NEUTRAL.axes
      {move_x, move_y, look_x, look_y}.each_with_index do |value, index|
        axes[index] = value.to_f32.clamp(-1_f32, 1_f32) if value
      end
      @pads[device] = axes
      self
    end

    # Sets the stick positions of virtual gamepad *device* as gameplay reads
    # them, after the radial dead zone: `analog(0, move_x: 0.5)` makes
    # `Gamepad#move` (and the `:move_x` action axis) read 0.5. Stick Y grows
    # downward. Unnamed components keep their current reading.
    def analog(device : Int32 = 0, *, move_x : Number? = nil, move_y : Number? = nil,
               look_x : Number? = nil, look_y : Number? = nil) : self
      axes = @pads[device]? || GamepadSample::NEUTRAL.axes
      current = GamepadSample.new(0_u16, axes)
      mx, my = current.reading(0)
      lx, ly = current.reading(2)
      raw = GamepadSample.reading(move_x.try(&.to_f32) || mx, move_y.try(&.to_f32) || my,
        look_x.try(&.to_f32) || lx, look_y.try(&.to_f32) || ly)
      4.times { |index| axes[index] = raw.axes[index] }
      @pads[device] = axes
      self
    end

    # Disconnects virtual gamepad *device* from the next frame.
    def disconnect(device : Int32 = 0) : self
      @pads.delete(device)
      self
    end

    # Ends the current frame and adds *frames* - 1 empty frames after it.
    def wait(frames : Int32 = 1) : self
      raise ArgumentError.new("Wait must be at least one frame") if frames < 1
      frames.times { flush }
      self
    end

    # Returns the tape, ending the current frame if it has input.
    def tape : Tape
      flush unless @buttons.empty? && @events.empty?
      Tape.new(@ticks)
    end

    private def flush : Nil
      analog = {} of Control => Float32
      @pads.each do |device, axes|
        axes.each_with_index { |value, index| analog[Control.new(:axis, index, device)] = value }
      end
      @ticks << Tick.new(@buttons, analog, @events)
      @buttons.clear
      @events.clear
    end
  end
end
