require "spec"
require "../src/garnet-input"

describe "Garnet::Input contexts, triggers, modifiers, haptics and glyphs" do
  it "stacks mapping contexts by priority and resolves bindings" do
    on_foot = Garnet::Input::MappingContext.new(:on_foot, priority: 0)
    on_foot.button(:interact, [Garnet::Input::Key::E.control])
    on_foot.button(:jump, [Garnet::Input::Key::Space.control], trigger: Garnet::Input::Trigger.tap(3))
    on_foot.axis(:steer, negative: [Garnet::Input::Key::A.control], positive: [Garnet::Input::Key::D.control])

    vehicle = Garnet::Input::MappingContext.new(:vehicle, priority: 10)
    vehicle.button(:interact, [Garnet::Input::Key::F.control])
    vehicle.axis(:steer,
      negative: [Garnet::Input::Key::A.control],
      positive: [Garnet::Input::Key::D.control],
      modifiers: [Garnet::Input::Modifier.invert, Garnet::Input::Modifier.scale(0.5_f32)])

    stack = Garnet::Input::ContextStack.new
    stack.push(on_foot)
    stack.push(vehicle)
    stack.active?(:vehicle).should be_true

    actions = Garnet::Input::Actions.new
    stack.apply(actions)

    actions.button(Garnet::Input::Key::F.control, true)
    actions.button(Garnet::Input::Key::D.control, true)
    actions.tick
    stack.evaluate_triggers(actions)

    actions.pressed?(:interact).should be_true
    stack.triggered?(:interact).should be_true
    stack.axis(actions, :steer).should be_close(-0.5_f32, 1e-5_f32)

    stack.pop(:vehicle)
    stack.active?(:vehicle).should be_false
    stack.apply(actions)
    actions.button(Garnet::Input::Key::E.control, true)
    actions.tick
    actions.pressed?(:interact).should be_true
  end

  it "evaluates Hold, Tap, MultiTap, Chord and Pulse triggers deterministically" do
    ctx = Garnet::Input::MappingContext.new(:combat)
    ctx.button(:charge, [Garnet::Input::Key::J.control], trigger: Garnet::Input::Trigger.hold(3))
    ctx.button(:quick, [Garnet::Input::Key::K.control], trigger: Garnet::Input::Trigger.tap(2))
    ctx.button(:dash, [Garnet::Input::Key::L.control], trigger: Garnet::Input::Trigger.multi_tap(2, 4))
    ctx.button(:shift, [Garnet::Input::Key::LeftShift.control])
    ctx.button(:heavy, [Garnet::Input::Key::H.control], trigger: Garnet::Input::Trigger.chord(:shift))
    ctx.button(:rapid, [Garnet::Input::Key::R.control], trigger: Garnet::Input::Trigger.pulse(2))

    stack = Garnet::Input::ContextStack.new
    stack.push(ctx)
    actions = Garnet::Input::Actions.new
    stack.apply(actions)

    # Hold fires on tick 3
    actions.button(Garnet::Input::Key::J.control, true)
    2.times do
      actions.tick
      stack.evaluate_triggers(actions)
      stack.triggered?(:charge).should be_false
    end
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:charge).should be_true

    # Tap fires on release within 2 ticks
    actions.button(Garnet::Input::Key::K.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:quick).should be_false
    actions.button(Garnet::Input::Key::K.control, false)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:quick).should be_true

    # MultiTap fires on second press within gap
    actions.button(Garnet::Input::Key::L.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:dash).should be_false
    actions.button(Garnet::Input::Key::L.control, false)
    actions.tick
    stack.evaluate_triggers(actions)
    actions.button(Garnet::Input::Key::L.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:dash).should be_true

    # Chord requires modifier action held
    actions.button(Garnet::Input::Key::H.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:heavy).should be_false
    actions.button(Garnet::Input::Key::H.control, false)
    actions.button(Garnet::Input::Key::LeftShift.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    actions.button(Garnet::Input::Key::H.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:heavy).should be_true

    # Pulse fires on press then every 2 ticks
    actions.button(Garnet::Input::Key::R.control, true)
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:rapid).should be_true
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:rapid).should be_false
    actions.tick
    stack.evaluate_triggers(actions)
    stack.triggered?(:rapid).should be_true
  end

  it "applies deadzone, curve, clamp and serializes contexts to JSON" do
    dz = Garnet::Input::Modifier.deadzone(0.2_f32, 0.8_f32)
    dz.apply(0.1_f32).should eq(0_f32)
    dz.apply(0.5_f32).should be_close(0.5_f32, 1e-5_f32)
    dz.apply(-0.9_f32).should be_close(-1_f32, 1e-5_f32)

    curve = Garnet::Input::Modifier.curve([
      Garnet::Input::CurvePoint.new(0_f32, 0_f32),
      Garnet::Input::CurvePoint.new(0.5_f32, 0.25_f32),
      Garnet::Input::CurvePoint.new(1_f32, 1_f32),
    ])
    curve.apply(0.5_f32).should be_close(0.25_f32, 1e-5_f32)
    curve.apply(-0.5_f32).should be_close(-0.25_f32, 1e-5_f32)

    ctx = Garnet::Input::MappingContext.new(:menu, priority: 5)
    ctx.button(:confirm, [Garnet::Input::Key::Enter.control], trigger: Garnet::Input::Trigger.press)
    json = ctx.to_json
    restored = Garnet::Input::MappingContext.from_json(json, {"confirm" => :confirm})
    restored.name.should eq("menu")
    restored.priority.should eq(5)
    restored.buttons[:confirm].controls.should eq([Garnet::Input::Key::Enter.control])
  end

  it "samples haptic patterns and mixes overlapping gamepad rumbles" do
    pattern = Garnet::Input::HapticPattern.new("impact", 0.4_f32, [
      Garnet::Input::HapticKey.new(0_f32, 1_f32, 0.5_f32),
      Garnet::Input::HapticKey.new(0.4_f32, 0_f32, 0_f32),
    ])
    parsed = Garnet::Input::HapticPattern.from_json(pattern.to_json)
    low, high = parsed.sample(0.2_f32)
    low.should be_close(0.5_f32, 1e-5_f32)
    high.should be_close(0.25_f32, 1e-5_f32)

    haptics = Garnet::Input::HapticMixer.new
    haptics.play(0, parsed)
    haptics.rumble(0, 0.2_f32, 0.8_f32, 0.1_f32)
    motors = haptics.motor_speeds(0)
    motors.low.should be_close(1_f32, 1e-5_f32)
    motors.high.should be_close(0.8_f32, 1e-5_f32)

    haptics.tick(0.2_f32)
    motors2 = haptics.motor_speeds(0)
    motors2.low.should be_close(0.5_f32, 1e-5_f32)
    motors2.high.should be_close(0.25_f32, 1e-5_f32)

    haptics.tick(0.25_f32)
    haptics.motor_speeds(0).should eq(Garnet::Input::RumbleMotor.new(0_f32, 0_f32))
  end

  it "maps actions to platform-specific controller prompt glyphs" do
    map = Garnet::Input::ActionMap.default
    glyphs = Garnet::Input::Glyphs.new
    glyphs.for_action(map, :confirm, Garnet::Input::DeviceKind::KeyboardMouse).should eq("key.enter")
    glyphs.for_action(map, :confirm, Garnet::Input::DeviceKind::Xbox).should eq("xbox.a")
    glyphs.for_action(map, :confirm, Garnet::Input::DeviceKind::PlayStation).should eq("play_station.cross")
    glyphs.for_action(map, :confirm, Garnet::Input::DeviceKind::Nintendo).should eq("nintendo.b")

    glyphs.register(Garnet::Input::DeviceKind::Xbox, Garnet::Input.button(:a), "custom.xbox_confirm")
    glyphs.for_action(map, :confirm, Garnet::Input::DeviceKind::Xbox).should eq("custom.xbox_confirm")
  end
end
