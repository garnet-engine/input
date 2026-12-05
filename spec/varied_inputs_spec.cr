require "spec"
require "../src/garnet-input"

private class RecordingHapticOutput
  include Garnet::Input::HapticOutput

  getter features_map = {} of Int32 => Garnet::Input::HapticFeatures
  getter rumbles = [] of Tuple(Int32, Garnet::Input::Rumble)
  getter leds = [] of Tuple(Int32, Garnet::Input::ControllerLED)
  getter trigger_effects = [] of Tuple(Int32, Garnet::Input::TriggerSide, Garnet::Input::TriggerEffect)

  def haptic_features(device : Int32) : Garnet::Input::HapticFeatures
    @features_map[device]? || Garnet::Input::HapticFeatures::None
  end

  def rumble(device : Int32, rumble : Garnet::Input::Rumble) : Nil
    @rumbles << {device, rumble}
  end

  def set_led(device : Int32, color : Garnet::Input::ControllerLED) : Nil
    @leds << {device, color}
  end

  def set_trigger_effect(device : Int32, side : Garnet::Input::TriggerSide, effect : Garnet::Input::TriggerEffect) : Nil
    @trigger_effects << {device, side, effect}
  end
end

describe "Controller identity, IMU motion, LEDs, adaptive triggers, and device switching" do
  it "detects PlayStation, Xbox, Nintendo, and generic controller families from VID/PID and names" do
    Garnet::Input::DeviceKind.detect("Unknown", 0x054C_u16).should eq(Garnet::Input::DeviceKind::PlayStation)
    Garnet::Input::DeviceKind.detect("Unknown", 0x057E_u16).should eq(Garnet::Input::DeviceKind::Nintendo)
    Garnet::Input::DeviceKind.detect("Unknown", 0x045E_u16).should eq(Garnet::Input::DeviceKind::Xbox)
    Garnet::Input::DeviceKind.detect("DualSense Wireless Controller").should eq(Garnet::Input::DeviceKind::PlayStation)
    Garnet::Input::DeviceKind.detect("Nintendo Switch Pro Controller").should eq(Garnet::Input::DeviceKind::Nintendo)
    Garnet::Input::DeviceKind.detect("Xbox Wireless Controller").should eq(Garnet::Input::DeviceKind::Xbox)
    Garnet::Input::DeviceKind.detect("USB Arcade Stick").should eq(Garnet::Input::DeviceKind::GenericGamepad)
  end

  it "tracks last_device_kind, gamepad info, IMU motion, and file drop events on Devices" do
    devices = Garnet::Input::Devices.new
    devices.last_device_kind.should eq(Garnet::Input::DeviceKind::KeyboardMouse)

    info = Garnet::Input::GamepadInfo.new(
      name: "DualSense",
      kind: Garnet::Input::DeviceKind::PlayStation,
      vendor_id: 0x054C_u16,
      has_gyro: true,
      has_accel: true,
      has_led: true,
      has_adaptive_triggers: true
    )
    devices.gamepad_info(1, info)
    devices.gamepad_motion(1, Garnet::Input::GamepadMotion.new({0.1_f32, -0.2_f32, 0.3_f32}, {0_f32, -9.8_f32, 0_f32}, 1.25))

    # Connect and press A on PlayStation pad
    devices.gamepad(1, Garnet::Input::GamepadSample::NEUTRAL)
    devices.update
    devices.gamepad(1, Garnet::Input::GamepadSample.reading(0, 0, buttons: 1_u16 << Garnet::Input::GamepadButton::A.value))
    devices.update
    devices.last_device_kind.should eq(Garnet::Input::DeviceKind::PlayStation)
    devices.gamepad_info?(1).should eq(info)
    devices.gamepad_motion?(1).try(&.gyro).should eq({0.1_f32, -0.2_f32, 0.3_f32})

    # Switch to Touch, then KeyboardMouse
    devices.touch(10_u64, :begin, 40, 60)
    devices.update
    devices.last_device_kind.should eq(Garnet::Input::DeviceKind::Touch)

    devices.key(:space, :press)
    devices.file_drop(["/tmp/level.tmj"])
    devices.update
    devices.last_device_kind.should eq(Garnet::Input::DeviceKind::KeyboardMouse)
    devices.dropped_files.map(&.paths).should eq([["/tmp/level.tmj"]])

    # Disconnect clears pad info and motion
    devices.disconnect_gamepad(1)
    devices.update
    devices.gamepad_info?(1).should be_nil
    devices.gamepad_motion?(1).should be_nil
  end

  it "syncs LED and adaptive trigger commands through HapticsDriver" do
    output = RecordingHapticOutput.new
    output.features_map[0] = Garnet::Input::HapticFeatures::Rumble |
                             Garnet::Input::HapticFeatures::LED |
                             Garnet::Input::HapticFeatures::AdaptiveTriggers

    haptics = Garnet::Input::Haptics.new
    driver = Garnet::Input::HapticsDriver.new(output)
    driver.sync(haptics, [0])

    haptics.set_led(0, 0_u8, 128_u8, 255_u8).should be_true
    weapon = Garnet::Input::TriggerEffect.weapon(0.2_f32, 0.7_f32, 0.85_f32)
    haptics.set_trigger_effect(0, Garnet::Input::TriggerSide::Right, weapon).should be_true

    driver.sync(haptics, [0])
    output.leds.should eq([{0, Garnet::Input::ControllerLED.new(0_u8, 128_u8, 255_u8)}])
    output.trigger_effects.should eq([{0, Garnet::Input::TriggerSide::Right, weapon}])
  end
end

describe "MultiTouchGestures and VirtualControls" do
  it "recognizes double-tap, long-press, 4-way swipe, pinch, rotate, and two-finger pan" do
    gestures = Garnet::Input::MultiTouchGestures.new(long_press_seconds: 0.4, swipe_threshold: 30_f32)

    # Double-tap
    gestures.touch(1_u64, :begin, 100, 100, 0.0)
    gestures.touch(1_u64, :end, 102, 100, 0.05)
    gestures.sample(0.05)
    gestures.taps.size.should eq(1)
    gestures.double_taps.should be_empty

    gestures.touch(2_u64, :begin, 105, 102, 0.15)
    gestures.touch(2_u64, :end, 105, 102, 0.20)
    gestures.sample(0.20)
    gestures.double_taps.size.should eq(1)

    # Long-press
    gestures.touch(3_u64, :begin, 50, 50, 1.0)
    gestures.sample(1.2)
    gestures.long_presses.should be_empty
    gestures.sample(1.45)
    gestures.long_presses.size.should eq(1)
    gestures.touch(3_u64, :end, 50, 50, 1.5)
    gestures.sample(1.5)
    gestures.taps.should be_empty

    # Upward swipe
    gestures.touch(4_u64, :begin, 100, 200, 2.0)
    gestures.touch(4_u64, :move, 102, 120, 2.05)
    gestures.touch(4_u64, :end, 102, 120, 2.08)
    gestures.sample(2.08)
    gestures.swipes.first[0].should eq(Garnet::Input::SwipeDirection::Up)

    # Two-finger pinch (2x scale), 90-deg rotation, and pan (+10, +20)
    gestures.touch(10_u64, :begin, 100, 100, 3.0)
    gestures.touch(11_u64, :begin, 200, 100, 3.0) # distance 100, centroid (150, 100), angle 0
    gestures.sample(3.0)
    gestures.pinching?.should be_true

    gestures.touch(10_u64, :move, 160, 20, 3.1)
    gestures.touch(11_u64, :move, 160, 220, 3.1) # distance 200, centroid (160, 120), angle +pi/2
    gestures.sample(3.1)
    gestures.pinch_scale.should be_close(2.0_f32, 0.01_f32)
    gestures.rotation.should be_close((::Math::PI / 2).to_f32, 0.01_f32)
    gestures.pan_delta[0].should be_close(10_f32, 0.01_f32)
    gestures.pan_delta[1].should be_close(20_f32, 0.01_f32)
  end

  it "routes multi-touch VirtualControls (floating stick, D-pad, button) into Actions and intercepts touches" do
    devices = Garnet::Input::Devices.new
    map = Garnet::Input::ActionMap.default
    actions = map.actions

    stick = Garnet::Input::VirtualStick.new(Garnet::Math::Rect.new(0_f32, 0_f32, 300_f32, 300_f32), radius: 50_f32, deadzone: 0.1_f32, floating: true)
    dpad = Garnet::Input::VirtualDPad.new({400_f32, 200_f32}, radius: 40_f32, deadzone: 0.2_f32)
    jump = Garnet::Input::VirtualButton.circle(:jump, 550, 220, 40, Garnet::Input.button(:a))

    controls = Garnet::Input::VirtualControls.new.add(stick).add(dpad).add(jump)
    interceptor = controls.attach(devices)

    # Finger 1 drags floating stick right; Finger 2 presses Jump; Finger 3 taps outside controls
    devices.touch(1_u64, :begin, 100, 150)
    devices.touch(1_u64, :move, 150, 150)
    devices.touch(2_u64, :begin, 550, 220)
    devices.touch(3_u64, :begin, 400, 40)
    devices.update

    # Fingers 1 and 2 were claimed by virtual controls; finger 3 reached gameplay
    devices.touches.size.should eq(1)
    devices.touches[3_u64]?.should_not be_nil

    controls.feed(actions)
    actions.tick
    stick.value[0].should be_close(1.0_f32, 0.01_f32)
    actions.axis(:move_x).should be_close(1.0_f32, 0.01_f32)
    actions.pressed?(:confirm).should be_true
    jump.pressed?.should be_true

    # D-pad diagonal
    devices.touch(4_u64, :begin, 425, 175)
    devices.update
    dpad.right?.should be_true
    dpad.up?.should be_true

    interceptor.close
  end
end

describe "SequenceTracker, ToggleState, CoyoteWindow, and Plugin ContextStack integration" do
  it "detects ordered combo sequences, accessibility toggles, and coyote-time grace windows" do
    actions = Garnet::Input::Actions.new
    actions.bind(:down, [Garnet::Input.key(:down)])
    actions.bind(:forward, [Garnet::Input.key(:right)])
    actions.bind(:attack, [Garnet::Input.key(:z)])

    combos = Garnet::Input::SequenceTracker.new.register(:hadouken, [:down, :forward, :attack], window_ticks: 5)
    toggle = Garnet::Input::ToggleState.new
    coyote = Garnet::Input::CoyoteWindow.new(duration_ticks: 3)

    actions.button(Garnet::Input.key(:down), true)
    actions.tick
    combos.update(actions)
    combos.triggered?(:hadouken).should be_false
    toggle.update(actions.pressed?(:down)).should be_true

    actions.button(Garnet::Input.key(:down), false)
    actions.button(Garnet::Input.key(:right), true)
    actions.tick
    combos.update(actions)
    combos.triggered?(:hadouken).should be_false

    actions.button(Garnet::Input.key(:right), false)
    actions.button(Garnet::Input.key(:z), true)
    actions.tick
    combos.update(actions)
    combos.triggered?(:hadouken).should be_true

    coyote.update(true).should be_true
    3.times { coyote.update(false).should be_true }
    coyote.update(false).should be_false
  end

  it "wires ContextStack and FileDropEvent into Input::Plugin" do
    world = Garnet::World.new
    plugin = Garnet::Input::Plugin.new(tick_mode: Garnet::Input::Plugin::TickMode::Frame)
    world.add_plugin(plugin)

    ctx = Garnet::Input::MappingContext.new("vehicle", priority: 10)
      .button(:boost, [Garnet::Input.key(:b)], trigger: Garnet::Input::Trigger.hold(2))
    world.resource(Garnet::Input::ContextStack).push(ctx)

    dropped = [] of Array(String)
    world.schedule.add(:update) { |current, _| current.events(Garnet::Input::FileDropEvent) { |event| dropped << event.paths } }

    devices = world.resource(Garnet::Input::Devices)
    devices.key(:b, :press)
    devices.file_drop(["map.tmj"])
    world.frame(1.0 / 60.0)
    dropped.should eq([["map.tmj"]])
    world.resource(Garnet::Input::ContextStack).triggered?(:boost).should be_false

    world.frame(1.0 / 60.0)
    world.resource(Garnet::Input::ContextStack).triggered?(:boost).should be_true
  end
end
