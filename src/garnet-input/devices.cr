module Garnet::Input
  # A key press, repeat or release that reached gameplay.
  record KeyEvent, key : Key, transition : Transition, modifiers : Modifiers = Modifiers::None

  # A mouse button press or release that reached gameplay, at the pointer's
  # logical position. *pointer* says which device pressed (a pen tip presses
  # the left button) with its pressure and tilt.
  record MouseButtonEvent, button : MouseButton, transition : Transition, x : Float32, y : Float32,
    modifiers : Modifiers = Modifiers::None, pointer : PointerInfo = PointerInfo::MOUSE

  # Pointer movement in logical coordinates, with the device's pressure and
  # tilt in *pointer*. A pen that changes pressure without moving reports a
  # move with zero delta.
  record MouseMoveEvent, x : Float32, y : Float32, dx : Float32, dy : Float32,
    pointer : PointerInfo = PointerInfo::MOUSE

  # Wheel or trackpad scrolling in lines. Positive *dy* scrolls up (away from
  # the user) and positive *dx* scrolls right, at logical pointer *x*, *y*.
  record ScrollEvent, dx : Float32, dy : Float32, x : Float32, y : Float32

  # Text typed by the user, after keyboard layout and IME processing.
  record TextEvent, text : String, preedit : Bool = false

  # A touch contact in logical coordinates. *id* is stable for one contact.
  # *pointer* tells a finger from a pen (Apple Pencil) and carries force and
  # tilt where the screen reports them.
  record TouchEvent, id : UInt64, phase : TouchPhase, x : Float32, y : Float32,
    pointer : PointerInfo = PointerInfo::TOUCH

  # The host window gained or lost input focus.
  record FocusEvent, focused : Bool

  # A gamepad connected or disconnected.
  record GamepadEvent, device : Int32, connected : Bool

  # A gamepad button changed state on *device* after UI routing.
  record GamepadButtonEvent, device : Int32, button : GamepadButton, pressed : Bool

  # Raw input offered to `Devices#intercept` handlers before gameplay.
  alias Event = KeyEvent | MouseButtonEvent | MouseMoveEvent | ScrollEvent | TextEvent | TouchEvent | FocusEvent

  # Reads and writes the host clipboard. Hosts that have one install it on
  # `Devices#clipboard`.
  abstract class Clipboard
    # Returns the clipboard text, or `nil` when it holds no text.
    abstract def text : String?
    # Replaces the clipboard text.
    abstract def text=(value : String)
  end

  # A handle that removes an input interceptor when closed.
  class Interceptor
    # :nodoc:
    def initialize(&@on_close : ->)
    end

    # Removes the interceptor. Repeated calls have no effect.
    def close : Nil
      callback, @on_close = @on_close, nil
      callback.try &.call
    end

    # Reports whether `#close` has run.
    def closed? : Bool
      @on_close.nil?
    end
  end

  # Current keyboard state as seen by gameplay.
  class Keyboard
    @held = Set(Key).new
    @pressed = Set(Key).new
    @released = Set(Key).new
    # Modifiers reported with the most recent key or pointer input.
    getter modifiers = Modifiers::None

    # Reports whether *key* is down.
    def held?(key : Key) : Bool
      @held.includes?(key)
    end

    # Reports whether *key* went down this frame.
    def pressed?(key : Key) : Bool
      @pressed.includes?(key)
    end

    # Reports whether *key* went up this frame.
    def released?(key : Key) : Bool
      @released.includes?(key)
    end

    # Yields each held key.
    def each_held(& : Key ->) : Nil
      @held.each { |key| yield key }
    end

    protected def begin_frame : Nil
      @pressed.clear
      @released.clear
    end

    protected def apply(key : Key, transition : Transition, modifiers : Modifiers) : Nil
      @modifiers = modifiers
      case transition
      in .press?
        @pressed.add(key) if @held.add?(key)
      in .release?
        @released.add(key) if @held.delete(key)
      in .repeat?
      end
    end
  end

  # Current mouse state as seen by gameplay, in logical coordinates.
  class Mouse
    # Pointer X in logical coordinates.
    getter x = 0_f32
    # Pointer Y in logical coordinates.
    getter y = 0_f32
    # Pointer movement since the previous frame.
    getter dx = 0_f32
    # :ditto:
    getter dy = 0_f32
    # Horizontal scroll this frame, in lines.
    getter wheel_x = 0_f32
    # Vertical scroll this frame, in lines. Positive scrolls up.
    getter wheel_y = 0_f32
    # Reports whether a position has been reported since the pointer entered.
    getter? inside = false
    # The device behind the latest pointer event, with its pressure and tilt.
    # A mouse reads pressure 1 while its left button is held, else 0.
    getter pointer : PointerInfo = PointerInfo::MOUSE

    # Pressure of the latest pointer event, from 0 to 1. See `#pointer`.
    def pressure : Float32
      @pointer.pressure
    end

    # Pen tilt of the latest pointer event in degrees. See `PointerInfo`.
    def tilt_x : Float32
      @pointer.tilt_x
    end

    # :ditto:
    def tilt_y : Float32
      @pointer.tilt_y
    end

    # The kind of device behind the latest pointer event.
    def pointer_type : PointerType
      @pointer.type
    end

    # Reports whether the latest pointer device is near the surface (always
    # true for a mouse).
    def in_range? : Bool
      @pointer.in_range
    end

    # Pointer position as a vector, in logical coordinates.
    def position : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(@x, @y)
    end

    # Pointer movement since the previous frame, as a vector.
    def delta : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(@dx, @dy)
    end

    # Scroll this frame in lines, as a vector (`wheel_x`, `wheel_y`).
    def wheel : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(@wheel_x, @wheel_y)
    end

    @held = 0_u8
    @pressed = 0_u8
    @released = 0_u8

    # Reports whether *button* is down.
    def held?(button : MouseButton) : Bool
      @held.bit(button.value) == 1
    end

    # Reports whether *button* went down this frame.
    def pressed?(button : MouseButton) : Bool
      @pressed.bit(button.value) == 1
    end

    # Reports whether *button* went up this frame.
    def released?(button : MouseButton) : Bool
      @released.bit(button.value) == 1
    end

    protected def begin_frame : Nil
      @dx = @dy = @wheel_x = @wheel_y = 0_f32
      @pressed = @released = 0_u8
    end

    protected def move(x : Float32, y : Float32) : Tuple(Float32, Float32)
      delta = @inside ? {x - @x, y - @y} : {0_f32, 0_f32}
      @dx += delta[0]
      @dy += delta[1]
      @x, @y = x, y
      @inside = true
      delta
    end

    protected def leave : Nil
      @inside = false
    end

    protected def point_with(info : PointerInfo) : Nil
      @pointer = info
    end

    protected def scroll(dx : Float32, dy : Float32) : Nil
      @wheel_x += dx
      @wheel_y += dy
    end

    protected def apply(button : MouseButton, transition : Transition) : Nil
      mask = 1_u8 << button.value
      if transition.press?
        @pressed |= mask if @held & mask == 0
        @held |= mask
      elsif transition.release?
        @released |= mask if @held & mask != 0
        @held &= ~mask
      end
    end
  end

  # One active touch contact.
  # *pointer* is the latest pressure, tilt and device type of the contact.
  record Touch, id : UInt64, x : Float32, y : Float32, start_x : Float32, start_y : Float32,
    pointer : PointerInfo = PointerInfo::TOUCH do
    # Current contact position as a vector.
    def position : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(x, y)
    end

    # Where the contact began, as a vector.
    def start : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(start_x, start_y)
    end
  end

  # Active touch contacts that reached gameplay, in logical coordinates.
  class Touches
    @active = {} of UInt64 => Touch
    @began = [] of Touch
    @ended = [] of Touch

    # Yields every active contact.
    def each(& : Touch ->) : Nil
      @active.each_value { |touch| yield touch }
    end

    # Returns the number of active contacts.
    def size : Int32
      @active.size
    end

    # Returns the contact with *id*, or `nil`.
    def []?(id : UInt64) : Touch?
      @active[id]?
    end

    # Contacts that began this frame.
    def began : Array(Touch)
      @began
    end

    # Contacts that ended or were cancelled this frame, at their last position.
    def ended : Array(Touch)
      @ended
    end

    protected def begin_frame : Nil
      @began.clear
      @ended.clear
    end

    protected def apply(event : TouchEvent) : Nil
      case event.phase
      in .begin?
        touch = Touch.new(event.id, event.x, event.y, event.x, event.y, event.pointer)
        @active[event.id] = touch
        @began << touch
      in .move?
        if touch = @active[event.id]?
          @active[event.id] = touch.copy_with(x: event.x, y: event.y, pointer: event.pointer)
        end
      in .end?, .cancel?
        if touch = @active.delete(event.id)
          @ended << touch.copy_with(x: event.x, y: event.y, pointer: event.pointer)
        end
      end
    end

    protected def cancel_all(& : TouchEvent ->) : Nil
      @active.values.each { |touch| yield TouchEvent.new(touch.id, :cancel, touch.x, touch.y, touch.pointer.copy_with(pressure: 0_f32)) }
    end
  end

  # Backend-neutral input state for one window or screen.
  #
  # Host adapters feed raw input with `#key`, `#mouse_move`, `#mouse_button`,
  # `#scroll`, `#text`, `#touch`, `#focus`, `#gamepad` and `#poll_gamepads`.
  # Coordinates are logical screen units (see `Scene::Screen`). Calls queue
  # input until `#update`, which `Input::Plugin` runs at the start of each
  # frame's `Input` phase. Feed and update on the world owner thread.
  #
  # `#update` offers each raw event to `#intercept` handlers in registration
  # order (the UI plugin registers one). Key and mouse releases are offered
  # (so a UI sees modifier and held-key releases) but cannot be withheld. A
  # claimed press never reaches
  # gameplay, but a release always follows a press that did. The
  # `#keyboard`, `#mouse`, `#touches` and `#gamepads` state then reflects only
  # unclaimed input, with pressed and released edges for the current frame.
  class Devices
    # Keyboard state.
    getter keyboard = Keyboard.new
    # Mouse state.
    getter mouse = Mouse.new
    # Touch contacts.
    getter touches = Touches.new
    # Haptic output (rumble) for the gamepads. See `Haptics`.
    getter haptics = Haptics.new
    # Connected standard gamepads. Each one rumbles through `#haptics`.
    getter gamepads : Gamepads(Gamepad)
    # Text typed this frame that no interceptor claimed.
    getter text = ""
    # Reports whether the host window has input focus.
    getter? focused = true
    # Latest gravity vector reported by a device's motion sensor, in g, or
    # `nil` when the host has none. X points right and Y points up in the
    # device's portrait orientation.
    getter motion : Tuple(Float32, Float32, Float32)? = nil
    # Cursor shape the host should show. UI or gameplay sets it each frame.
    property cursor = Cursor::Arrow
    # Asks the host to lock the pointer: the cursor is hidden and held in
    # the window, and `Mouse#delta` keeps reporting relative movement (in
    # logical units) with no edge to stop it. `Mouse#position` is then a
    # virtual, unbounded position. Desktop hosts apply it after each frame;
    # hosts without a pointer ignore it.
    property? pointer_lock = false
    # Host clipboard, when the platform has one.
    property clipboard : Clipboard? = nil
    # Device family of the most recent active user input (for live prompt glyph switching).
    getter last_device_kind : DeviceKind = DeviceKind::KeyboardMouse

    @queue = [] of Event
    @interceptors = [] of Tuple(Interceptor, Proc(Event, Bool))
    @pad_interceptors = [] of Tuple(Interceptor, Proc(Int32, Gamepad, Nil))
    @key_route = DigitalRoute(Key).new
    @button_route = DigitalRoute(MouseButton).new
    @claimed_touches = Set(UInt64).new
    @pad_snapshot : Tuple(Hash(Int32, GamepadSample), Hash(Int32, UInt64)?)? = nil
    @pad_updates = [] of Tuple(Int32, GamepadSample?)
    @raw_pads = {} of Int32 => GamepadSample
    @pad_held = {} of Int32 => UInt16
    @pad_events = [] of GamepadButtonEvent
    @connections = [] of GamepadEvent
    @pad_infos = {} of Int32 => GamepadInfo
    @pad_motions = {} of Int32 => GamepadMotion
    @pending_drops = [] of FileDropEvent
    @dropped_files = [] of FileDropEvent
    @live = true
    @recording : Array(Tick)? = nil
    @recorded_pads = {} of Int32 => UInt16
    @replay : Tape? = nil
    @replay_index = 0
    @virtual_pads = {} of Int32 => Tuple(UInt16, StaticArray(Float32, 6))
    @replay_pointer : Tuple(Float32, Float32)? = nil
    @text_buffer = IO::Memory.new
    # Whether the left button is physically down, claimed or not; a mouse's
    # pressure follows it.
    @left_down = false

    def initialize
      haptics = @haptics
      @gamepads = Gamepads(Gamepad).new { Gamepad.new.tap(&.haptics = haptics) }
    end

    # Returns the number of completed `#update` calls.
    getter frame = 0_u64

    # Queues a key transition from the host.
    def key(key : Key, transition : Transition, modifiers : Modifiers = Modifiers::None) : Nil
      @queue << KeyEvent.new(key, transition, modifiers) if @live
    end

    # Queues a pointer position in logical coordinates. Hosts with pens pass
    # the pen's *pointer* info (see `PointerInfo.pen`); a mouse's pressure is
    # filled in from its left button.
    def mouse_move(x : Number, y : Number, pointer : PointerInfo = PointerInfo::MOUSE) : Nil
      return unless @live
      x, y = x.to_f32, y.to_f32
      return unless x.finite? && y.finite?
      @queue << MouseMoveEvent.new(x, y, 0_f32, 0_f32, pointer.clamped)
    end

    # Reports that the pointer left the window.
    def mouse_leave : Nil
      @mouse.leave if @live
    end

    # Queues a mouse button transition at the last reported pointer position.
    # A pen tip touching down presses `MouseButton::Left` with its *pointer*
    # info.
    def mouse_button(button : MouseButton, transition : Transition, modifiers : Modifiers = Modifiers::None,
                     pointer : PointerInfo = PointerInfo::MOUSE) : Nil
      @queue << MouseButtonEvent.new(button, transition, 0_f32, 0_f32, modifiers, pointer.clamped) if @live
    end

    # Queues scrolling in lines. Positive *dy* scrolls up.
    def scroll(dx : Number, dy : Number) : Nil
      @queue << ScrollEvent.new(dx.to_f32, dy.to_f32, 0_f32, 0_f32) if @live
    end

    # Queues typed text.
    def text(value : String | Char) : Nil
      @queue << TextEvent.new(value.to_s) if @live
    end

    # Offers a composition preview to editors only. An empty string clears it.
    def text_preedit(value : String) : Nil
      @queue << TextEvent.new(value, preedit: true) if @live
    end

    # Queues a touch transition in logical coordinates. *pointer* carries
    # force, tilt and the pen type for a stylus on the screen.
    def touch(id : UInt64, phase : TouchPhase, x : Number, y : Number, pointer : PointerInfo = PointerInfo::TOUCH) : Nil
      @queue << TouchEvent.new(id, phase, x.to_f32, y.to_f32, pointer.clamped) if @live
    end

    # Queues a focus change. Losing focus releases held keys, buttons,
    # touches and gamepad state on the next `#update`.
    def focus(focused : Bool) : Nil
      @queue << FocusEvent.new(focused) if @live
    end

    # Records the latest gravity vector from a motion sensor.
    def motion(x : Number, y : Number, z : Number) : Nil
      @motion = {x.to_f32, y.to_f32, z.to_f32} if @live
    end

    # Records hardware metadata (name, `DeviceKind`, sensor capabilities) for gamepad *id*.
    def gamepad_info(id : Int32, info : GamepadInfo) : Nil
      @pad_infos[id] = info if @live
    end

    # Returns the recorded hardware metadata for gamepad *id*, or `nil`.
    def gamepad_info?(id : Int32) : GamepadInfo?
      @pad_infos[id]?
    end

    # Records the latest gyroscope/accelerometer reading for gamepad *id*.
    def gamepad_motion(id : Int32, motion : GamepadMotion) : Nil
      @pad_motions[id] = motion if @live
    end

    # Returns the latest IMU motion reading for gamepad *id*, or `nil`.
    def gamepad_motion?(id : Int32) : GamepadMotion?
      @pad_motions[id]?
    end

    # Queues an OS file drag-and-drop event.
    def file_drop(paths : Enumerable(String)) : Nil
      return unless @live
      list = paths.to_a
      @pending_drops << FileDropEvent.new(list) unless list.empty?
    end

    # File drag-and-drop events received on this update.
    def dropped_files : Array(FileDropEvent)
      @dropped_files
    end

    # Queues a sample for one gamepad, for callback-style hosts.
    def gamepad(id : Int32, sample : GamepadSample) : Nil
      @pad_updates << {id, sample} if @live
    end

    # Queues the disconnection of one gamepad.
    def disconnect_gamepad(id : Int32) : Nil
      @pad_updates << {id, nil} if @live
    end

    # Queues a snapshot of every connected gamepad, for polling hosts.
    # Devices missing from *samples* disconnect. See `Gamepads#poll` for
    # *generations*.
    #
    # Event-driven hosts (such as `Platform::SDLGamepads`) pass the button
    # *presses* they saw since the last snapshot, as `{device, button}` in
    # the order they happened. Their `GamepadButtonEvent`s are emitted in
    # that order, ahead of the frame's other gamepad events, so two pads
    # pressing Start in one frame keep their order. A press released before
    # the snapshot (a complete tap) is held for this frame, so it is still
    # seen as a press and released on the next one.
    def poll_gamepads(samples : Hash(Int32, GamepadSample), generations : Hash(Int32, UInt64)? = nil,
                      presses : Enumerable(Tuple(Int32, GamepadButton))? = nil) : Nil
      return unless @live
      if presses
        ordered = presses.select { |(id, _)| samples.has_key?(id) }
        unless ordered.empty?
          samples = samples.dup
          ordered.each do |(id, button)|
            sample = samples[id]
            samples[id] = GamepadSample.new(sample.buttons | (1_u16 << button.value), sample.axes)
          end
          @pad_presses.concat(ordered)
        end
      end
      @pad_snapshot = {samples, generations}
    end

    # Host press order for the next update (see `#poll_gamepads`).
    @pad_presses = [] of Tuple(Int32, GamepadButton)

    # Registers *block* to see raw input before gameplay. Return `true` to
    # claim the event. Handlers run in registration order during `#update`.
    def intercept(&block : Event -> Bool) : Interceptor
      handle = Interceptor.new { @interceptors.reject! { |entry| entry[0].closed? } }
      @interceptors << {handle, block}
      handle
    end

    # Registers *block* to route each focused, connected gamepad before
    # gameplay. Claim edges with `Gamepad#claim`.
    def intercept_gamepads(&block : Int32, Gamepad ->) : Interceptor
      handle = Interceptor.new { @pad_interceptors.reject! { |entry| entry[0].closed? } }
      @pad_interceptors << {handle, block}
      handle
    end

    # Starts capturing raw input, one `Tick` per `#update`, for `#recording`:
    # keys with modifiers, pointer moves, mouse buttons and scrolling at their
    # pointer positions, typed text, touches, focus changes and gamepads.
    #
    # Input is captured as the host delivered it, before `#intercept`
    # handlers claim anything, so a replay offers it to the same handlers
    # again. See `#replay` for keeping claims identical.
    def record : Nil
      @recording = [] of Tick
      @recorded_pads.clear
    end

    # Returns the input captured since `#record`, or `nil` when not recording.
    #
    # Each tick also lists the rumble requests (`Tick#haptics`) gameplay made
    # during its frame, so a spec can assert that a replay rumbles the same
    # way. They are output: a replay does not play them back.
    def recording : Tape?
      @recording.try do |ticks|
        current = @haptics.requests
        ticks = ticks.dup
        ticks[-1] = ticks[-1].with_haptics(current) unless ticks.empty? || current.empty?
        Tape.new(ticks)
      end
    end

    # Stops capturing and returns the recorded tape.
    def stop_recording : Tape?
      tape = recording
      @recording = nil
      tape
    end

    # Replays *tape* through the same path as live input, one tick per
    # `#update`. Host input is ignored until the tape ends.
    #
    # Replayed input goes through `#intercept` handlers exactly like live
    # input, in a window or headless, so the UI claims it again from its
    # current state. A replay is therefore deterministic when that state
    # matches the recording: the same UI tree, laid out at the same
    # `Scene::Screen` size (a headless world needs a `Scene::Screen` resource
    # of the window's logical size, or the UI never lays out and claims
    # nothing), and the same fixed step per frame.
    def replay(tape : Tape) : Nil
      @replay = tape
      @replay_index = 0
      @virtual_pads.clear
      @replay_pointer = @mouse.inside? ? {@mouse.x, @mouse.y} : nil
      @live = false
      @queue << FocusEvent.new(true)
    end

    # Reports whether a replay is in progress.
    def replaying? : Bool
      !@replay.nil?
    end

    # Applies queued input and yields each unclaimed event to *block*.
    #
    # Pressed and released edges reset first, so they describe this update.
    def update(& : Event ->) : Nil
      @keyboard.begin_frame
      @mouse.begin_frame
      @touches.begin_frame
      @pad_events.clear
      @connections.clear
      @dropped_files = @pending_drops
      @pending_drops = [] of FileDropEvent
      @text_buffer.clear
      record_haptics(@haptics.begin_frame)
      feed_replay
      record_frame if @recording
      @queue.each do |event|
        case event
        in KeyEvent
          next if event.key.unknown?
          @last_device_kind = DeviceKind::KeyboardMouse if event.transition.press?
          # Interceptors see releases too; gameplay gets the release only if
          # it got the press.
          claimed?(event) if event.transition.release? && @focused
          forward = @key_route.forward?(event.key, event.transition) { !@focused || claimed?(event) }
          if forward
            @keyboard.apply(event.key, event.transition, event.modifiers)
            yield event
          end
        in MouseButtonEvent
          next if event.transition.repeat?
          @last_device_kind = DeviceKind::KeyboardMouse if event.transition.press?
          @left_down = event.transition.press? if event.button.left?
          pointer = pressure(event.pointer)
          @mouse.point_with(pointer)
          positioned = event.copy_with(x: @mouse.x, y: @mouse.y, pointer: pointer)
          # Interceptors see releases (to end their own presses); gameplay
          # gets the release only if it got the press.
          claimed?(positioned) if event.transition.release?
          if @button_route.forward?(event.button, event.transition) { !@focused || claimed?(positioned) }
            @mouse.apply(event.button, event.transition)
            yield positioned
          end
        in MouseMoveEvent
          dx, dy = @mouse.move(event.x, event.y)
          pointer = pressure(event.pointer)
          @mouse.point_with(pointer)
          moved = event.copy_with(dx: dx, dy: dy, pointer: pointer)
          claimed?(moved)
          yield moved
        in ScrollEvent
          positioned = event.copy_with(x: @mouse.x, y: @mouse.y)
          unless claimed?(positioned)
            @mouse.scroll(event.dx, event.dy)
            yield positioned
          end
        in TextEvent
          unless !@focused || claimed?(event) || event.preedit
            @text_buffer << event.text
            yield event
          end
        in TouchEvent
          @last_device_kind = DeviceKind::Touch if event.phase.begin?
          claimed = claimed?(event)
          @claimed_touches.add(event.id) if claimed && event.phase.begin?
          if @claimed_touches.includes?(event.id)
            @claimed_touches.delete(event.id) if event.phase.end? || event.phase.cancel?
          else
            @touches.apply(event)
            yield event
          end
        in FocusEvent
          next if event.focused == @focused
          @focused = event.focused
          claimed?(event)
          release_all { |release| yield release } unless event.focused
          yield event
        end
      end
      @queue.clear
      @text = @text_buffer.empty? ? "" : @text_buffer.to_s
      update_gamepads
      @frame += 1
    end

    # Applies queued input, discarding the events.
    def update : Nil
      update { }
    end

    # Gamepad buttons that changed this frame after UI routing.
    def gamepad_events : Array(GamepadButtonEvent)
      @pad_events
    end

    # Gamepad connections and disconnections this frame.
    def gamepad_connections : Array(GamepadEvent)
      @connections
    end

    # Returns the raw sample last reported for gamepad *id*, before dead zones and routing.
    def raw_gamepad(id : Int32) : GamepadSample?
      @raw_pads[id]?
    end

    # A mouse presses with 1 while its left button is down; pens and
    # touches report their own pressure.
    private def pressure(pointer : PointerInfo) : PointerInfo
      return pointer unless pointer.type.mouse?
      pointer.copy_with(pressure: @left_down ? 1_f32 : 0_f32)
    end

    # Attaches the rumble requests of the frame that just ended to its tick.
    private def record_haptics(requests : Array(HapticRequest)) : Nil
      return if requests.empty?
      ticks = @recording || return
      ticks[-1] = ticks[-1].with_haptics(requests) unless ticks.empty?
    end

    private def claimed?(event : Event) : Bool
      @interceptors.any? { |(handle, block)| !handle.closed? && block.call(event) }
    end

    private def release_all(& : Event ->) : Nil
      @key_route.cancel.each do |key|
        @keyboard.apply(key, :release, Modifiers::None)
        yield KeyEvent.new(key, :release)
      end
      @left_down = false
      @mouse.point_with(@mouse.pointer.copy_with(pressure: 0_f32))
      @button_route.cancel.each do |button|
        @mouse.apply(button, :release)
        yield MouseButtonEvent.new(button, :release, @mouse.x, @mouse.y, pointer: @mouse.pointer)
      end
      @touches.cancel_all { |cancel| @touches.apply(cancel); yield cancel }
      @claimed_touches.clear
    end

    private def update_gamepads : Nil
      if snapshot = @pad_snapshot
        samples, generations = snapshot
        @raw_pads.select!(samples.keys)
        samples.each { |id, sample| @raw_pads[id] = sample }
        @gamepads.poll(samples, focused: @focused, generations: generations)
        @pad_snapshot = nil
      end
      @pad_updates.each do |(id, sample)|
        if sample
          @raw_pads[id] = sample
          @gamepads.sample(id, sample, focused: @focused)
        else
          @raw_pads.delete(id)
          @gamepads.disconnect(id)
        end
      end
      @pad_updates.clear
      @gamepads.blur unless @focused
      @gamepads.drain_connections do |id, connected|
        @connections << GamepadEvent.new(id, connected)
        @haptics.support(id, HapticFeatures::None) unless connected
        unless connected
          @pad_infos.delete(id)
          @pad_motions.delete(id)
          if held = @pad_held.delete(id)
            GamepadButton.each { |button| @pad_events << GamepadButtonEvent.new(id, button, false) if held.bit(button.value) == 1 }
          end
        end
      end
      first_event = @pad_events.size
      @gamepads.each do |id, pad|
        @pad_interceptors.each { |(handle, block)| block.call(id, pad) unless handle.closed? } if @focused && pad.connected?
        previous = @pad_held[id]? || 0_u16
        mask = 0_u16
        GamepadButton.each { |button| mask |= 1_u16 << button.value if pad.held?(button) }
        changed = mask ^ previous
        unless changed.zero?
          GamepadButton.each do |button|
            bit = 1_u16 << button.value
            if changed & bit != 0
              pressed = mask & bit != 0
              @pad_events << GamepadButtonEvent.new(id, button, pressed)
              @last_device_kind = gamepad_kind(id) if pressed
            end
          end
        end
        if pad.connected? && (pad.move[0] != 0 || pad.move[1] != 0 || pad.look[0] != 0 || pad.look[1] != 0)
          @last_device_kind = gamepad_kind(id)
        end
        @pad_held[id] = mask
      end
      order_presses(first_event)
    end

    private def gamepad_kind(id : Int32) : DeviceKind
      @pad_infos[id]?.try(&.kind) || DeviceKind::GenericGamepad
    end

    # Moves this update's presses that the host ordered to the front of its
    # gamepad events, in host order.
    private def order_presses(first : Int32) : Nil
      return if @pad_presses.empty?
      added = @pad_events[first..]
      ordered = [] of GamepadButtonEvent
      @pad_presses.each do |(id, button)|
        if event = added.find { |candidate| candidate.pressed && candidate.device == id && candidate.button == button }
          ordered << event unless ordered.includes?(event)
        end
      end
      @pad_presses.clear
      return if ordered.empty?
      @pad_events[first..] = ordered + added.reject { |event| ordered.includes?(event) }
    end

    private def record_frame : Nil
      ticks = @recording.not_nil!
      buttons = [] of Tuple(Control, Bool)
      analog = {} of Control => Float32
      events = [] of Event
      # Mouse buttons and scrolling carry the pointer position they apply at.
      x, y = @mouse.inside? ? {@mouse.x, @mouse.y} : {Float32::NAN, Float32::NAN}
      @queue.each do |event|
        case event
        in KeyEvent
          events << event unless event.key.unknown?
        in MouseButtonEvent
          events << event.copy_with(x: x, y: y)
        in MouseMoveEvent
          x, y = event.x, event.y
          events << event
        in ScrollEvent
          events << event.copy_with(x: x, y: y)
        in TextEvent, TouchEvent, FocusEvent
          events << event
        end
      end
      pads = current_pad_samples
      @recorded_pads.each_key do |id|
        unless pads.has_key?(id)
          mask = @recorded_pads[id]
          GamepadButton.each { |button| buttons << {Control.new(:button, button.value, id), false} if mask.bit(button.value) == 1 }
        end
      end
      @recorded_pads.select!(pads.keys)
      pads.each do |id, sample|
        previous = @recorded_pads[id]? || 0_u16
        changed = previous ^ sample.buttons
        GamepadButton.each do |button|
          buttons << {Control.new(:button, button.value, id), sample.buttons.bit(button.value) == 1} if changed.bit(button.value) == 1
        end
        @recorded_pads[id] = sample.buttons
        sample.axes.each_with_index do |value, axis|
          analog[Control.new(:axis, axis, id)] = value.finite? ? value.clamp(-1_f32, 1_f32) : 0_f32
        end
      end
      ticks << Tick.new(buttons, analog, events)
    end

    # Samples that this update will apply, layered over the last known state.
    private def current_pad_samples : Hash(Int32, GamepadSample)
      pads = @pad_snapshot.try(&.[0].dup) || @raw_pads.dup
      @pad_updates.each do |(id, sample)|
        sample ? (pads[id] = sample) : pads.delete(id)
      end
      pads
    end

    private def feed_replay : Nil
      tape = @replay || return
      if @replay_index >= tape.size
        @replay = nil
        @live = true
        return
      end
      tick = tape[@replay_index]
      @replay_index += 1
      tick.buttons.each do |(control, down)|
        case control.kind
        when .key?
          @queue << KeyEvent.new(Key.from_value?(control.id) || Key::Unknown, down ? Transition::Press : Transition::Release)
        when .button?
          mask, axes = @virtual_pads[control.device]? || {0_u16, GamepadSample::NEUTRAL.axes}
          bit = 1_u16 << control.id
          @virtual_pads[control.device] = {down ? mask | bit : mask & ~bit, axes}
        when .mouse_button?
          if button = MouseButton.from_value?(control.id)
            @queue << MouseButtonEvent.new(button, down ? Transition::Press : Transition::Release, 0_f32, 0_f32)
          end
        end
      end
      tick.events.each do |event|
        case event
        when MouseMoveEvent
          @replay_pointer = {event.x, event.y}
        when MouseButtonEvent, ScrollEvent
          # Restore the recorded pointer position if no move led there.
          position = {event.x, event.y}
          if event.x.finite? && @replay_pointer != position
            pointer = event.is_a?(MouseButtonEvent) ? event.pointer : PointerInfo::MOUSE
            @queue << MouseMoveEvent.new(event.x, event.y, 0_f32, 0_f32, pointer)
            @replay_pointer = position
          end
        end
        @queue << event
      end
      present = Set(Int32).new
      tick.analog.each do |control, value|
        next unless 0 <= control.id < 6
        present.add(control.device)
        mask, axes = @virtual_pads[control.device]? || {0_u16, GamepadSample::NEUTRAL.axes}
        axes[control.id] = value
        @virtual_pads[control.device] = {mask, axes}
      end
      @virtual_pads.select!(present)
      @pad_snapshot = {@virtual_pads.transform_values { |(mask, axes)| GamepadSample.new(mask, axes) }, nil}
    end
  end
end
