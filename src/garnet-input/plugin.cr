require "garnet-ecs"
require "../garnet-input"

module Garnet::Input
  # Raised for invalid input configuration.
  class Error < Garnet::Error
  end

  # Marks an entity as a local player in *seat* (0 for the first player).
  #
  # `Input::Plugin` gives each `Player` an `ActionState` built from the
  # entity's `Controls` (or the plugin's map). Seats with *keyboard* receive
  # keyboard and mouse input; by default only seat 0 does. Each seat receives
  # the gamepad assigned to it in `Devices#gamepads`, which the plugin fills
  # automatically when `auto_assign_gamepads` is on.
  struct Player < Garnet::Component
    # Local player index, from zero.
    getter seat : Int32
    # Whether this seat reads the keyboard and mouse.
    getter? keyboard : Bool

    def initialize(@seat : Int32 = 0, keyboard : Bool? = nil)
      raise ArgumentError.new("Player seat must be nonnegative") if @seat < 0
      @keyboard = keyboard.nil? ? @seat == 0 : keyboard
    end
  end

  # Overrides the action map for one `Player` entity.
  struct Controls < Garnet::Component
    # Bindings for this player. Changes apply on the next frame.
    getter map : ActionMap

    def initialize(@map : ActionMap)
    end
  end

  # Action state of one `Player`, updated by `Input::Plugin` each tick.
  #
  # Read it like the global `Actions`: `entity[ActionState].pressed?(:confirm)`.
  struct ActionState < Garnet::Component
    # The seat this state belongs to.
    getter seat : Int32
    # The underlying actions, for advanced queries.
    getter actions : Actions

    def initialize(@seat : Int32, @actions : Actions)
    end

    # See `Actions#pressed?`.
    def pressed?(action : Symbol) : Bool
      @actions.pressed?(action)
    end

    # See `Actions#released?`.
    def released?(action : Symbol) : Bool
      @actions.released?(action)
    end

    # See `Actions#held?`.
    def held?(action : Symbol) : Bool
      @actions.held?(action)
    end

    # See `Actions#consume?`.
    def consume?(action : Symbol) : Bool
      @actions.consume?(action)
    end

    # See `Actions#press`.
    def press(action : Symbol) : Nil
      @actions.press(action)
    end

    # See `Actions#axis`.
    def axis(name : Symbol) : Float32
      @actions.axis(name)
    end

    # See `Actions#vector`.
    def vector(name : Symbol) : Tuple(Float32, Float32)
      @actions.vector(name)
    end

    # See `Actions#vec2`.
    def vec2(name : Symbol) : Garnet::Math::Vec2
      @actions.vec2(name)
    end
  end

  # Emitted when `Plugin#capture_binding` assigns a control, or with a `nil`
  # control when the capture was cancelled with Escape.
  record BindingCaptured, action : Symbol, control : Control?

  # Installs engine-managed input into a `World`.
  #
  # Resources: `Devices` (raw state), `Actions` (the global action map, fed
  # from every keyboard and pad) and `ActionMap` (its bindings; mutate it to
  # rebind). Events: `KeyEvent`, `MouseButtonEvent`, `MouseMoveEvent`,
  # `ScrollEvent`, `TextEvent`, `TouchEvent`, `FocusEvent`, `GamepadEvent`
  # and `GamepadButtonEvent`, all after UI claims.
  #
  # Systems:
  # - `input.devices` (Input phase, first): applies host input, emits events
  #   and feeds the global `Actions`;
  # - `input.players`: feeds each `Player`'s `ActionState`;
  # - `input.actions`: ticks every action map, at the start of each
  #   `FixedUpdate` tick by default (`TickMode::Fixed`), or once per frame
  #   in `Input` (`TickMode::Frame`).
  #
  # With `TickMode::Fixed`, read actions from `FixedUpdate` systems: a press
  # that arrives in a frame without a fixed tick waits for the next one, so
  # it is never lost. Use `TickMode::Frame` for games that read actions in
  # `Update`.
  class Plugin
    include Garnet::Plugin

    # When action maps advance.
    enum TickMode
      Fixed
      Frame
    end

    # Which devices feed the global `Actions` (each `Player`'s `ActionState`
    # always hears only its own seat).
    enum GlobalDevices
      # The keyboard, mouse and every connected gamepad, joined or not (the
      # default): any controller can drive menus.
      All
      # The keyboard and mouse, and only gamepads assigned to a seat (see
      # `Gamepads#assign` and `auto_assign_gamepads`), so a pad that has not
      # joined cannot confirm or pause.
      KeyboardAndSeated
      # Only devices that feed a `Player`: the keyboard and mouse while some
      # `Player` reads them, and gamepads assigned to a seat.
      Seated
    end

    private class Feed
      @masks = {} of Int32 => UInt16
      @analog = Set(Int32).new
      @any_mask = 0_u16
      @any_analog = false
      @seen = [] of Int32
      @axes = StaticArray(Float32, 6).new(0_f32)

      def initialize(@per_device : Bool)
      end

      def digital(actions : Actions, transitions : Array(Tuple(ControlKind, Int32, Bool))) : Nil
        transitions.each do |(kind, id, down)|
          actions.button(Control.new(kind, id, ANY_DEVICE), down)
          actions.button(Control.new(kind, id, KEYBOARD_DEVICE), down) if @per_device
        end
      end

      def pads(actions : Actions, pads : Gamepads(Gamepad), & : Int32 -> Bool) : Nil
        any = 0_u16
        @axes.fill(0_f32)
        @seen.clear
        pads.each do |id, pad|
          next unless pad.connected? && yield(id)
          @seen << id
          mask = 0_u16
          GamepadButton.each { |button| mask |= 1_u16 << button.value if pad.held?(button) }
          values = {pad.move[0].to_f32, pad.move[1].to_f32, pad.look[0].to_f32, pad.look[1].to_f32, pad.triggers[0], pad.triggers[1]}
          if @per_device
            send(actions, id, @masks[id]? || 0_u16, mask)
            values.each_with_index { |value, axis| actions.analog(Control.new(:axis, axis, id), value) }
            @analog.add(id)
          end
          @masks[id] = mask
          any |= mask
          values.each_with_index { |value, axis| @axes[axis] = value if value.abs > @axes[axis].abs }
        end
        @masks.reject! do |id, mask|
          next false if @seen.includes?(id)
          if @per_device
            send(actions, id, mask, 0_u16)
            6.times { |axis| actions.clear_axis(Control.new(:axis, axis, id)) } if @analog.delete(id)
          end
          true
        end
        send(actions, ANY_DEVICE, @any_mask, any)
        @any_mask = any
        if @seen.empty?
          6.times { |axis| actions.clear_axis(Control.new(:axis, axis, ANY_DEVICE)) } if @any_analog
          @any_analog = false
        else
          @axes.each_with_index { |value, axis| actions.analog(Control.new(:axis, axis, ANY_DEVICE), value) }
          @any_analog = true
        end
      end

      private def send(actions : Actions, device : Int32, before : UInt16, after : UInt16) : Nil
        changed = before ^ after
        return if changed.zero?
        GamepadButton.each do |button|
          bit = 1_u16 << button.value
          actions.button(Control.new(:button, button.value, device), after & bit != 0) if changed & bit != 0
        end
      end
    end

    private class Seat
      getter actions = Actions.new
      getter feed = Feed.new(per_device: false)
      property map : ActionMap
      property revision = -1

      def initialize(@map)
      end
    end

    # Raw device state, also available as a world resource.
    getter devices = Devices.new
    # Global actions, fed from every keyboard and gamepad.
    getter actions = Actions.new
    # Bindings for the global actions and for players without `Controls`.
    getter map : ActionMap
    # When action maps advance.
    getter tick_mode : TickMode
    # Whether newly connected pads are assigned to the lowest free `Player` seat.
    property? auto_assign_gamepads : Bool
    # Which devices feed the global `Actions`.
    property global_devices : GlobalDevices
    # Consumed presses shared by the global and every player's actions.
    getter ledger = PressLedger.new
    # Priority-ordered mapping context stack managed by this plugin.
    getter contexts = ContextStack.new
    # Envelope-based haptic mixer fed into `Devices#haptics`.
    getter haptic_mixer = HapticMixer.new

    @feed = Feed.new(per_device: true)
    @transitions = [] of Tuple(ControlKind, Int32, Bool)
    @seats = {} of Entity => Seat
    @revision = -1
    @context_revision = 0
    @capture : Tuple(Symbol, Int32?)? = nil
    @unassigned = [] of Int32
    @free_seats = [] of Int32
    @captured_pad : BindingCaptured? = nil
    @pad_route : Interceptor? = nil

    # *global_devices* chooses which devices feed the global `Actions`; see
    # `GlobalDevices`. Use `:keyboard_and_seated` in games with local
    # multiplayer joining, so an unjoined pad cannot drive menus.
    def initialize(@map : ActionMap = ActionMap.default, @tick_mode : TickMode = TickMode::Fixed,
                   @auto_assign_gamepads : Bool = true, @global_devices : GlobalDevices = GlobalDevices::All)
      @actions.ledger = @ledger
    end

    def build(world : World) : Nil
      world.add_resource(@devices)
      world.add_resource(@actions)
      world.add_resource(@map)
      world.add_resource(@contexts)
      world.add_resource(@haptic_mixer)
      world.schedule.add(:input, order: Int32::MIN + 100, name: "input.devices") { |world_arg, dt| process(world_arg, dt) }
      world.schedule.add(:input, order: Int32::MIN + 200, name: "input.players") { |world_arg, _| players(world_arg) }
      if @tick_mode.fixed?
        world.schedule.add(:fixed_update, order: Int32::MIN, name: "input.actions") { |world_arg, _| tick(world_arg) }
      else
        world.schedule.add(:input, order: Int32::MIN + 300, name: "input.actions") { |world_arg, _| tick(world_arg) }
      end
      world.on_remove(Player) { |entity, _| @seats.delete(entity) }
      @pad_route = @devices.intercept_gamepads { |_, pad| capture_pad(pad) }
    end

    def close(world : World) : Nil
      world.remove_resource(Devices) if world.resource?(Devices).same?(@devices)
      world.remove_resource(Actions) if world.resource?(Actions).same?(@actions)
      world.remove_resource(ActionMap) if world.resource?(ActionMap).same?(@map)
      world.remove_resource(ContextStack) if world.resource?(ContextStack).same?(@contexts)
      world.remove_resource(HapticMixer) if world.resource?(HapticMixer).same?(@haptic_mixer)
      @seats.clear
      @pad_route.try &.close
    end

    # Starts recording raw input. See `Devices#record`.
    def record : Nil
      @devices.record
    end

    # Returns the input recorded since `#record`.
    def recording : Tape?
      @devices.recording
    end

    # Replays *tape* through the live input path, one tick per frame. Each
    # frame should advance exactly one fixed step for a deterministic replay,
    # and the UI must match the recording (see `Devices#replay`).
    def replay(tape : Tape) : Nil
      @devices.replay(tape)
    end

    # Reports whether a replay is in progress.
    def replaying? : Bool
      @devices.replaying?
    end

    # Presses global action *action* for the next tick; see `Actions#press`.
    def press(action : Symbol) : Nil
      sync_map
      @actions.press(action)
    end

    # Binds the next key, mouse button or gamepad button that reaches gameplay
    # to *action*, replacing *slot* (or appending when `nil`). Escape cancels.
    # The captured press does not trigger actions. Emits `BindingCaptured`.
    def capture_binding(action : Symbol, slot : Int32? = nil) : Nil
      raise Error.new("Unknown action #{action}") unless @map.buttons.includes?(action)
      @capture = {action, slot}
    end

    # Reports whether `#capture_binding` is waiting for input.
    def capturing? : Bool
      !@capture.nil?
    end

    private def process(world : World, dt : Float64 = 0.0) : Nil
      @transitions.clear
      @devices.update do |event|
        case event
        in KeyEvent
          world.emit(event)
          unless event.transition.repeat? || capture?(world, Control.new(:key, event.key.value, ANY_DEVICE), event.transition, event.key.escape?)
            @transitions << {ControlKind::Key, event.key.value, event.transition.press?}
          end
        in MouseButtonEvent
          world.emit(event)
          unless capture?(world, Control.new(:mouse_button, event.button.value, ANY_DEVICE), event.transition, false)
            @transitions << {ControlKind::MouseButton, event.button.value, event.transition.press?}
          end
        in MouseMoveEvent then world.emit(event)
        in ScrollEvent    then world.emit(event)
        in TextEvent      then world.emit(event)
        in TouchEvent     then world.emit(event)
        in FocusEvent
          world.emit(event)
        end
      end
      @devices.gamepad_connections.each { |event| world.emit(event) }
      @devices.gamepad_events.each { |event| world.emit(event) }
      @devices.dropped_files.each { |event| world.emit(event) }
      if captured = @captured_pad
        world.emit(captured)
        @captured_pad = nil
      end
      sync_haptic_mixer(dt)
      sync_map
      pads = @devices.gamepads
      if @global_devices.seated?
        keyboard = false
        world.query(Player) { |_, player| keyboard ||= player.keyboard? }
        @feed.digital(@actions, keyboard ? @transitions : NO_TRANSITIONS)
      else
        @feed.digital(@actions, @transitions)
      end
      all = @global_devices.all?
      @feed.pads(@actions, pads) { |id| all || !pads.player(id).nil? }
    end

    private NO_TRANSITIONS = [] of Tuple(ControlKind, Int32, Bool)

    private def sync_haptic_mixer(dt : Float64) : Nil
      return unless dt.finite? && dt >= 0
      @haptic_mixer.tick(dt.to_f32)
      @devices.gamepads.each do |id, pad|
        next unless pad.connected?
        motors = @haptic_mixer.motor_speeds(id)
        if motors.low > 0_f32 || motors.high > 0_f32
          @devices.haptics.rumble(id, motors.low, motors.high, 50.milliseconds)
        end
      end
    end

    private def sync_map : Nil
      if @contexts.revision != @context_revision
        @context_revision = @contexts.revision
        unless @contexts.empty?
          @contexts.apply(@actions)
          @revision = @map.revision
          return
        end
      end
      return if @map.revision == @revision
      @map.apply(@actions)
      @revision = @map.revision
    end

    private def capture?(world : World, control : Control, transition : Transition, escape : Bool) : Bool
      return false unless transition.press?
      capture = @capture || return false
      @capture = nil
      action, slot = capture
      if escape
        world.emit(BindingCaptured.new(action, nil))
      else
        slot ? @map.rebind(action, slot, control) : @map.rebind(action, Int32::MAX, control)
        world.emit(BindingCaptured.new(action, control))
      end
      true
    end

    private def capture_pad(pad : Gamepad) : Nil
      capture = @capture || return
      GamepadButton.each do |button|
        next unless pad.claim(button) { true }
        action, slot = capture
        control = Input.button(button)
        @map.rebind(action, slot || Int32::MAX, control)
        @captured_pad = BindingCaptured.new(action, control)
        @capture = nil
        return
      end
    end

    private def players(world : World) : Nil
      pads = @devices.gamepads
      assign(world, pads) if @auto_assign_gamepads
      world.query(Player) do |entity, player|
        map = entity[Controls]?.try(&.map) || @map
        seat = @seats[entity]?
        unless seat
          seat = Seat.new(map)
          seat.actions.ledger = @ledger
          @seats[entity] = seat
          entity << ActionState.new(player.seat, seat.actions)
        end
        if !seat.map.same?(map) || seat.revision != map.revision
          seat.map = map
          map.apply(seat.actions)
          seat.revision = map.revision
        end
        seat.feed.digital(seat.actions, @transitions) if player.keyboard?
        device = pads.device(player.seat)
        seat.feed.pads(seat.actions, pads) { |id| id == device }
      end
    end

    private def assign(world : World, pads : Gamepads(Gamepad)) : Nil
      @unassigned.clear
      pads.each { |id, pad| @unassigned << id if pad.connected? && pads.player(id).nil? }
      return if @unassigned.empty?
      @free_seats.clear
      world.query(Player) { |_, player| @free_seats << player.seat if pads.device(player.seat).nil? }
      @free_seats.sort!.uniq!
      @unassigned.sort!.zip?(@free_seats) do |id, seat|
        pads.assign(id, seat) if seat
      end
    end

    private def tick(world : World) : Nil
      @ledger.begin_tick
      @actions.tick
      @contexts.evaluate_triggers(@actions) unless @contexts.empty?
      @seats.each_value(&.actions.tick)
    end
  end
end
