require "spec"
require "../src/garnet-input"

private alias I = Garnet::Input

private class FakeOutput
  include I::HapticOutput

  getter played = [] of Tuple(Int32, I::Rumble)
  property features = {} of Int32 => I::HapticFeatures

  def haptic_features(device : Int32) : I::HapticFeatures
    @features[device]? || I::HapticFeatures::None
  end

  def rumble(device : Int32, rumble : I::Rumble) : Nil
    @played << {device, rumble}
  end
end

private def connect(devices : I::Devices, id = 0)
  devices.gamepad(id, I::GamepadSample::NEUTRAL)
  devices.update
end

describe I::Haptics do
  it "records requests from Gamepad#rumble with clamped strengths, even with no host" do
    devices = I::Devices.new
    connect(devices)
    pad = devices.gamepads[0]
    pad.haptic_features.none?.should be_true
    pad.rumble(1.5, 0.25, 200.milliseconds, right_trigger: -1).should be_false
    pad.stop_rumble.should be_false
    devices.haptics.requests.should eq([
      I::HapticRequest.new(0, I::Rumble.new(1_f32, 0.25_f32, 0_f32, 0_f32, 200.milliseconds)),
      I::HapticRequest.new(0, I::Rumble::NONE),
    ])
    devices.update
    devices.haptics.requests.should be_empty
  end

  it "reports support once the host's driver syncs features" do
    devices = I::Devices.new
    connect(devices)
    output = FakeOutput.new
    output.features[0] = I::HapticFeatures::Rumble
    I::HapticsDriver.new(output).sync(devices.haptics, [0])
    pad = devices.gamepads[0]
    pad.haptic_features.should eq(I::HapticFeatures::Rumble)
    pad.rumble(0.5, 0.5, 1.second).should be_true
    pad.rumble(0, 0, 1.second, left_trigger: 1).should be_false
    pad.stop_rumble.should be_true
  end

  it "does not rumble a disconnected or standalone pad, and forgets features on disconnect" do
    devices = I::Devices.new
    connect(devices, 3)
    devices.haptics.support(3, I::HapticFeatures::Rumble | I::HapticFeatures::TriggerRumble)
    pad = devices.gamepads[3]
    devices.disconnect_gamepad(3)
    devices.update
    pad.rumble(1, 1, 1.second).should be_false
    devices.haptics.features(3).none?.should be_true
    I::Gamepad.new.rumble(1, 1, 1.second).should be_false
  end

  it "plays new requests once, stops them when their duration ends and stops on blur" do
    devices = I::Devices.new
    connect(devices)
    output = FakeOutput.new
    output.features[0] = I::HapticFeatures::Rumble
    driver = I::HapticsDriver.new(output)
    start = Time.instant
    driver.sync(devices.haptics, [0], now: start)
    devices.gamepads[0].rumble(0.75, 0.5, 100.milliseconds)
    driver.sync(devices.haptics, [0], now: start)
    driver.sync(devices.haptics, [0], now: start + 50.milliseconds)
    output.played.should eq([{0, I::Rumble.new(0.75_f32, 0.5_f32, 0_f32, 0_f32, 100.milliseconds)}])
    driver.active.should eq([0])
    driver.sync(devices.haptics, [0], now: start + 100.milliseconds)
    output.played.last.should eq({0, I::Rumble::NONE})
    driver.active.should be_empty

    devices.update
    devices.gamepads[0].rumble(1, 1, 10.seconds)
    driver.sync(devices.haptics, [0], now: start + 1.second)
    driver.sync(devices.haptics, [0], focused: false, now: start + 1.second)
    output.played.last.should eq({0, I::Rumble::NONE})
    output.played.size.should eq(4)
  end

  it "skips pads the output cannot drive and stops effects of pads that disconnect" do
    devices = I::Devices.new
    connect(devices, 0)
    connect(devices, 1)
    output = FakeOutput.new
    output.features[1] = I::HapticFeatures::Rumble
    driver = I::HapticsDriver.new(output)
    driver.sync(devices.haptics, [0, 1])
    devices.haptics.rumble(0, 1, 1, 1.second)
    devices.haptics.rumble(1, 1, 1, 1.second)
    driver.sync(devices.haptics, [0, 1])
    output.played.map(&.[0]).should eq([1])
    driver.sync(devices.haptics, [0])
    driver.active.should be_empty
    driver.stop
  end

  it "plays requests made before a Devices#update only once" do
    devices = I::Devices.new
    output = FakeOutput.new
    output.features[0] = I::HapticFeatures::Rumble
    driver = I::HapticsDriver.new(output)
    connect(devices)
    driver.sync(devices.haptics, [0])
    devices.haptics.rumble(0, 1, 0, 1.second)
    devices.update
    devices.haptics.rumble(0, 0, 1, 1.second)
    driver.sync(devices.haptics, [0])
    driver.sync(devices.haptics, [0])
    output.played.map { |(_, rumble)| rumble.high }.should eq([1_f32])
    driver.stop
    output.played.last.should eq({0, I::Rumble::NONE})
  end

  it "treats zero strengths and zero durations as stops" do
    I::Rumble::NONE.stop?.should be_true
    I::Rumble.clamped(1, 1, Time::Span.zero).stop?.should be_true
    I::Rumble.clamped(1, 1, -1.second).duration.should eq(Time::Span.zero)
    I::Rumble.clamped(Float64::NAN, 0, 1.second).stop?.should be_true
    I::Rumble.clamped(0, 0, 1.second, right_trigger: 0.5).stop?.should be_false
  end

  it "records each frame's rumble requests into the tape and keeps them through JSON" do
    world = Garnet::World.new
    plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
    devices = world.resource(I::Devices)
    world.schedule.add(:update) do |current, _|
      current.events(I::GamepadButtonEvent) do |event|
        devices.gamepads[event.device].rumble(1, 0.5, 250.milliseconds) if event.pressed
      end
    end
    tape = I::Tape.build do |script|
      script.stick(0).wait # connect first: attaching never presses
      script.button(:a, true).wait
      script.button(:a, false).wait(2)
    end
    plugin.replay(tape)
    devices.record
    5.times { world.frame(0_f32) }
    recorded = devices.recording || fail "not recording"
    expected = {1, I::HapticRequest.new(0, I::Rumble.new(1_f32, 0.5_f32, 0_f32, 0_f32, 250.milliseconds))}
    recorded.haptics.should eq([expected])
    copy = I::Tape.from_json(recorded.to_json)
    copy.haptics.should eq([expected])

    # Replaying the recording rumbles the same way.
    second = Garnet::World.new
    replayer = second.add_plugin(I::Plugin.new(tick_mode: :frame))
    other = second.resource(I::Devices)
    second.schedule.add(:update) do |current, _|
      current.events(I::GamepadButtonEvent) do |event|
        other.gamepads[event.device].rumble(1, 0.5, 250.milliseconds) if event.pressed
      end
    end
    replayer.replay(copy)
    other.record
    5.times { second.frame(0_f32) }
    (other.stop_recording || fail "not recording").haptics.should eq([expected])
  end
end
