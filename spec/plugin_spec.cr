require "spec"
require "../src/garnet-input"

private alias I = Garnet::Input

private def input_world(mode = I::Plugin::TickMode::Fixed)
  world = Garnet::World.new
  plugin = world.add_plugin(I::Plugin.new(tick_mode: mode))
  {world, plugin}
end

private def pad(buttons = [] of I::GamepadButton, lx = 0_f32, ly = 0_f32)
  mask = 0_u16
  buttons.each { |button| mask |= 1_u16 << button.value }
  I::GamepadSample.new(mask, StaticArray[lx, ly, 0_f32, 0_f32, -1_f32, -1_f32])
end

describe I::Devices do
  it "tracks keyboard edges and held state per update" do
    devices = I::Devices.new
    devices.key(:a, :press)
    devices.update
    devices.keyboard.pressed?(I::Key::A).should be_true
    devices.keyboard.held?(I::Key::A).should be_true
    devices.update
    devices.keyboard.pressed?(I::Key::A).should be_false
    devices.keyboard.held?(I::Key::A).should be_true
    devices.key(:a, :release)
    devices.update
    devices.keyboard.released?(I::Key::A).should be_true
  end

  it "gives interceptors first claim and still delivers releases of forwarded keys" do
    devices = I::Devices.new
    claim = false
    devices.intercept { |event| claim && event.is_a?(I::KeyEvent) }
    devices.key(:space, :press)
    devices.update
    devices.keyboard.held?(I::Key::Space).should be_true
    claim = true
    devices.key(:space, :release)
    devices.key(:enter, :press)
    seen = [] of I::Event
    devices.update { |event| seen << event }
    devices.keyboard.held?(I::Key::Space).should be_false
    devices.keyboard.held?(I::Key::Enter).should be_false
    seen.should eq([I::KeyEvent.new(I::Key::Space, :release)] of I::Event)
  end

  it "offers key releases to interceptors without letting them withhold one" do
    devices = I::Devices.new
    offered = [] of I::KeyEvent
    devices.intercept do |event|
      next false unless event.is_a?(I::KeyEvent)
      offered << event
      event.key.tab?
    end
    devices.key(:left_shift, :press)
    devices.key(:tab, :press, I::Modifiers::Shift)
    devices.update
    devices.key(:tab, :release, I::Modifiers::Shift)
    devices.key(:left_shift, :release, I::Modifiers::Shift)
    devices.update
    offered.map { |event| {event.key, event.transition} }.should eq([
      {I::Key::LeftShift, I::Transition::Press}, {I::Key::Tab, I::Transition::Press},
      {I::Key::Tab, I::Transition::Release}, {I::Key::LeftShift, I::Transition::Release},
    ])
    devices.keyboard.released?(I::Key::LeftShift).should be_true
    devices.keyboard.released?(I::Key::Tab).should be_false
  end

  it "tracks mouse position deltas, buttons and scroll in logical units" do
    devices = I::Devices.new
    devices.mouse_move(10, 20)
    devices.update
    devices.mouse_move(15, 18)
    devices.mouse_button(:left, :press)
    devices.scroll(0, 2)
    events = [] of I::Event
    devices.update { |event| events << event }
    devices.mouse.x.should eq(15)
    devices.mouse.dx.should eq(5)
    devices.mouse.dy.should eq(-2)
    devices.mouse.pressed?(I::MouseButton::Left).should be_true
    devices.mouse.wheel_y.should eq(2)
    events.compact_map(&.as?(I::MouseButtonEvent)).first.x.should eq(15)
  end

  it "keeps claimed touches away from gameplay for their whole contact" do
    devices = I::Devices.new
    devices.intercept { |event| event.is_a?(I::TouchEvent) && event.x < 50 }
    devices.touch(1, :begin, 10, 10)
    devices.touch(2, :begin, 100, 10)
    devices.update
    devices.touches.size.should eq(1)
    devices.touch(1, :move, 200, 10)
    devices.touch(2, :end, 120, 10)
    devices.update
    devices.touches.size.should eq(0)
    devices.touches.ended.map(&.x).should eq([120_f32])
  end

  it "releases held input on focus loss" do
    devices = I::Devices.new
    devices.key(:w, :press)
    devices.mouse_button(:right, :press)
    devices.update
    devices.focus(false)
    devices.update
    devices.keyboard.held?(I::Key::W).should be_false
    devices.mouse.held?(I::MouseButton::Right).should be_false
    devices.focused?.should be_false
  end

  it "reports gamepad connections and routed button edges" do
    devices = I::Devices.new
    devices.intercept_gamepads { |_, gamepad| gamepad.claim(:b) { true } }
    devices.poll_gamepads({3 => pad})
    devices.update
    devices.gamepad_connections.should eq([I::GamepadEvent.new(3, true)])
    devices.poll_gamepads({3 => pad([I::GamepadButton::A, I::GamepadButton::B])})
    devices.update
    devices.gamepad_events.should eq([I::GamepadButtonEvent.new(3, I::GamepadButton::A, true)])
    devices.poll_gamepads({} of Int32 => I::GamepadSample)
    devices.update
    devices.gamepad_connections.should eq([I::GamepadEvent.new(3, false)])
    devices.gamepad_events.should eq([I::GamepadButtonEvent.new(3, I::GamepadButton::A, false)])
  end

  it "emits host-ordered presses first and holds a tap between snapshots for one update" do
    devices = I::Devices.new
    devices.poll_gamepads({2 => pad, 9 => pad})
    devices.update
    start = I::GamepadButton::Start
    # Pad 9 pressed Start first, then pad 2 tapped it (already released).
    devices.poll_gamepads({2 => pad, 9 => pad([start])}, nil, [{9, start}, {2, start}])
    devices.update
    devices.gamepad_events.should eq([I::GamepadButtonEvent.new(9, start, true), I::GamepadButtonEvent.new(2, start, true)])
    devices.gamepads[2].pressed?(start).should be_true
    devices.poll_gamepads({2 => pad, 9 => pad([start])})
    devices.update
    devices.gamepad_events.should eq([I::GamepadButtonEvent.new(2, start, false)])
  end
end

describe I::Plugin do
  it "feeds the default map from keyboard and any gamepad and ticks on the fixed step" do
    world, plugin = input_world
    actions = world.resource(I::Actions)
    plugin.devices.key(:d, :press)
    world.frame(1_f32 / 60)
    actions.vector(:move).should eq({1_f32, 0_f32})
    actions.pressed?(:menu_right).should be_true
    world.frame(1_f32 / 60)
    actions.pressed?(:menu_right).should be_false
    plugin.devices.key(:d, :release)
    plugin.devices.poll_gamepads({0 => pad})
    world.frame(1_f32 / 60)
    plugin.devices.poll_gamepads({0 => pad([I::GamepadButton::A], ly: 1_f32)})
    world.frame(1_f32 / 60)
    actions.axis(:move_y).should be > 0.9_f32
    actions.held?(:confirm).should be_true
  end

  it "keeps a press for the next fixed tick when a frame has none" do
    world, plugin = input_world
    actions = world.resource(I::Actions)
    seen = 0
    world.schedule.add(:fixed_update) { |_, _| seen += 1 if actions.pressed?(:confirm) }
    plugin.devices.key(:enter, :press)
    world.frame(0.001_f32)
    seen.should eq(0)
    world.frame(1_f32 / 60)
    seen.should eq(1)
  end

  it "ticks once per frame in frame mode" do
    world, plugin = input_world(I::Plugin::TickMode::Frame)
    plugin.devices.key(:p, :press)
    world.frame(0_f32)
    world.resource(I::Actions).pressed?(:pause).should be_true
  end

  it "emits raw events into the world" do
    world, plugin = input_world
    keys = [] of I::KeyEvent
    world.schedule.add(:update) { |w, _| w.events(I::KeyEvent) { |event| keys << event } }
    plugin.devices.key(:q, :press)
    world.frame(0_f32)
    keys.map(&.key).should eq([I::Key::Q])
  end

  it "gives each local player its own action state and gamepad" do
    world, plugin = input_world
    one = world.spawn(I::Player.new(0))
    two = world.spawn(I::Player.new(1))
    plugin.devices.poll_gamepads({7 => pad, 9 => pad})
    world.frame(1_f32 / 60)
    plugin.devices.gamepads.device(0).should eq(7)
    plugin.devices.gamepads.device(1).should eq(9)
    plugin.devices.key(:enter, :press)
    plugin.devices.poll_gamepads({7 => pad, 9 => pad([I::GamepadButton::Start])})
    world.frame(1_f32 / 60)
    one[I::ActionState].pressed?(:confirm).should be_true
    one[I::ActionState].pressed?(:pause).should be_false
    two[I::ActionState].pressed?(:confirm).should be_false
    two[I::ActionState].pressed?(:pause).should be_true
  end

  it "uses a player's own Controls map" do
    world, plugin = input_world
    map = I::ActionMap.new.button(:jump, [I::Key::J.control])
    player = world.spawn(I::Player.new(0), I::Controls.new(map))
    world.frame(1_f32 / 60)
    plugin.devices.key(:j, :press)
    world.frame(1_f32 / 60)
    player[I::ActionState].pressed?(:jump).should be_true
  end

  it "captures the next press as a new binding" do
    world, plugin = input_world
    captured = [] of I::BindingCaptured
    world.schedule.add(:update) { |w, _| w.events(I::BindingCaptured) { |event| captured << event } }
    plugin.capture_binding(:confirm, 0)
    plugin.devices.key(:z, :press)
    world.frame(1_f32 / 60)
    world.resource(I::Actions).pressed?(:confirm).should be_false
    captured.map(&.control).should eq([I::Key::Z.control])
    plugin.devices.key(:z, :release)
    world.frame(1_f32 / 60)
    plugin.devices.key(:z, :press)
    world.frame(1_f32 / 60)
    world.resource(I::Actions).pressed?(:confirm).should be_true
  end

  it "replays a scripted tape through the live path and records the same input" do
    world, plugin = input_world
    tape = I::Tape.build do |script|
      script.press(:right).wait(3).release(:right).wait
      script.stick(0, move_x: 1).wait(2)
    end
    plugin.record
    plugin.replay(tape)
    plugin.devices.key(:left, :press) # ignored while replaying
    xs = [] of Float32
    world.schedule.add(:fixed_update, order: 10) { |w, _| xs << w.resource(I::Actions).axis(:move_x) }
    6.times { world.frame(1_f32 / 60) }
    xs.should eq([1_f32, 1_f32, 1_f32, 0_f32, 1_f32, 1_f32])
    recorded = I::Tape.from_json(plugin.recording.not_nil!.to_json)
    other, replayer = input_world
    replayer.replay(recorded)
    ys = [] of Float32
    other.schedule.add(:fixed_update, order: 10) { |w, _| ys << w.resource(I::Actions).axis(:move_x) }
    6.times { other.frame(1_f32 / 60) }
    ys.should eq(xs)
  end
end

describe I::ActionMap do
  it "persists rebinding as JSON overlaid on declared actions" do
    map = I::ActionMap.default
    map.rebind(:confirm, 0, I::Key::F.control)
    copy = I::ActionMap.default.merge_json(map.to_json)
    copy.controls(:confirm).first.should eq(I::Key::F.control)
    copy.controls(:confirm).count(I::Key::F.control).should eq(1)
    copy.reset.controls(:confirm).first.should eq(I::Key::Enter.control)
  end

  it "saves and loads a settings file" do
    path = File.tempname("garnet-bindings", ".json")
    begin
      map = I::ActionMap.default.rebind(:pause, [I::Key::Tab.control])
      map.save(path)
      loaded = I::ActionMap.default
      loaded.load(path).should be_true
      loaded.controls(:pause).should eq([I::Key::Tab.control])
    ensure
      File.delete?(path)
    end
  end
end

describe "Garnet::Input::Plugin devices and sharing" do
  it "keeps unseated pads out of the global actions when asked" do
    world = Garnet::World.new
    plugin = world.add_plugin(I::Plugin.new(global_devices: :keyboard_and_seated))
    actions = world.resource(I::Actions)
    plugin.devices.poll_gamepads({4 => pad})
    world.frame(1_f32 / 60)
    plugin.devices.poll_gamepads({4 => pad([I::GamepadButton::Start])})
    world.frame(1_f32 / 60)
    actions.held?(:pause).should be_false
    plugin.devices.key(:p, :press)
    world.frame(1_f32 / 60)
    actions.pressed?(:pause).should be_true

    world.spawn(I::Player.new(0))
    plugin.devices.poll_gamepads({4 => pad})
    world.frame(1_f32 / 60)
    plugin.devices.poll_gamepads({4 => pad([I::GamepadButton::A])})
    world.frame(1_f32 / 60)
    plugin.devices.gamepads.player(4).should eq(0)
    actions.held?(:confirm).should be_true
  end

  it "hears only devices that feed players in seated mode" do
    world = Garnet::World.new
    plugin = world.add_plugin(I::Plugin.new(global_devices: :seated))
    actions = world.resource(I::Actions)
    plugin.devices.key(:p, :press)
    world.frame(1_f32 / 60)
    actions.held?(:pause).should be_false
  end

  it "blocks the same key in players' actions once the global map consumes it" do
    world, plugin = input_world
    player = world.spawn(I::Player.new(0))
    world.frame(1_f32 / 60)
    seen = [] of Bool
    world.schedule.add(:fixed_update, order: 10) do |w, _|
      next unless w.resource(I::Actions).consume?(:cancel)
      seen << player[I::ActionState].pressed?(:pause)
    end
    plugin.devices.key(:escape, :press)
    world.frame(1_f32 / 60)
    seen.should eq([false])
  end

  it "presses a global action from code for the next tick" do
    world, plugin = input_world
    plugin.press(:confirm)
    world.frame(1_f32 / 60)
    world.resource(I::Actions).pressed?(:confirm).should be_true
  end

  it "binds no keys to the default look vector" do
    map = I::ActionMap.default
    map.axis_binding(:look_x).negative.should be_empty
    map.axis_binding(:look_x).positive.should be_empty
    map.axis_binding(:look_y).analog.size.should eq(1)
  end
end
