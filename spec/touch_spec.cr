require "spec"
require "../src/garnet-input"

private alias Phase = Garnet::Input::TouchPhase
private alias Orientation = Garnet::Input::ScreenOrientation

describe Garnet::Input::TouchGestures do
  it "holds a horizontal swipe with depth from its length until the finger lifts" do
    g = Garnet::Input::TouchGestures.new(threshold: 10_f32, length: 100_f32, min_hold: 0.0)
    g.touch(1_u64, Phase::Begin, 200_f32, 100_f32, 0.0)
    g.touch(1_u64, Phase::Move, 205_f32, 101_f32, 0.01)
    g.sample(0.016)
    g.swiping?.should be_false
    g.touch(1_u64, Phase::Move, 150_f32, 104_f32, 0.03)
    g.sample(0.033)
    g.swiping?.should be_true
    g.swipe_began?.should be_true
    g.swipe.should be_close(-0.5_f32, 1e-6)
    g.touch(1_u64, Phase::Move, 20_f32, 110_f32, 0.2)
    g.sample(0.2)
    g.swipe_began?.should be_false
    g.swipe.should eq(-1_f32)
    g.sample(0.9)
    g.swiping?.should be_true
    g.touch(1_u64, Phase::End, 20_f32, 110_f32, 1.0)
    g.sample(1.01)
    g.swiping?.should be_false
    g.swipe_ended?.should be_true
    g.swipe.should eq(0_f32)
    g.taps.should be_empty
  end

  it "reports a flick that starts and ends between samples for at least one sample and min_hold" do
    g = Garnet::Input::TouchGestures.new(threshold: 10_f32, length: 100_f32, min_hold: 0.1)
    g.touch(7_u64, Phase::Begin, 0_f32, 0_f32, 0.0)
    g.touch(7_u64, Phase::Move, 80_f32, 5_f32, 0.02)
    g.touch(7_u64, Phase::End, 80_f32, 5_f32, 0.03)
    g.sample(0.5)
    g.swiping?.should be_true
    g.swipe.should be_close(0.8_f32, 1e-6)
    g.sample(0.516)
    g.swiping?.should be_false
    g.swipe_ended?.should be_true

    g.touch(8_u64, Phase::Begin, 0_f32, 0_f32, 1.0)
    g.touch(8_u64, Phase::Move, 50_f32, 0_f32, 1.01)
    g.touch(8_u64, Phase::End, 50_f32, 0_f32, 1.02)
    g.sample(1.03)
    g.sample(1.06)
    g.swiping?.should be_true
    g.sample(1.12)
    g.swiping?.should be_false
  end

  it "ignores vertical drags, keeps one swipe owner and lets other touches tap" do
    g = Garnet::Input::TouchGestures.new(threshold: 10_f32, length: 100_f32, min_hold: 0.0)
    g.touch(1_u64, Phase::Begin, 100_f32, 100_f32, 0.0)
    g.touch(1_u64, Phase::Move, 112_f32, 160_f32, 0.05)
    g.sample(0.05)
    g.swiping?.should be_false
    g.touch(1_u64, Phase::End, 112_f32, 160_f32, 0.1)
    g.sample(0.1)
    g.taps.should be_empty

    g.touch(2_u64, Phase::Begin, 100_f32, 100_f32, 1.0)
    g.touch(2_u64, Phase::Move, 140_f32, 100_f32, 1.05)
    g.touch(3_u64, Phase::Begin, 400_f32, 50_f32, 1.06)
    g.touch(3_u64, Phase::Move, 300_f32, 52_f32, 1.07)
    g.touch(4_u64, Phase::Begin, 600_f32, 300_f32, 1.08)
    g.touch(4_u64, Phase::End, 603_f32, 302_f32, 1.12)
    g.sample(1.12)
    g.owner.should eq(2_u64)
    g.swipe.should be_close(0.4_f32, 1e-6)
    g.taps.should eq([Garnet::Input::TouchGestures::Tap.new(4_u64, 603_f32, 302_f32)])
    g.sample(1.13)
    g.taps.should be_empty
  end

  it "rejects slow or moving touches as taps and releases a cancelled swipe at once" do
    g = Garnet::Input::TouchGestures.new(threshold: 10_f32, length: 100_f32, tap_seconds: 0.3, min_hold: 0.5)
    g.touch(1_u64, Phase::Begin, 10_f32, 10_f32, 0.0)
    g.touch(1_u64, Phase::End, 10_f32, 10_f32, 0.6)
    g.touch(2_u64, Phase::Begin, 10_f32, 10_f32, 1.0)
    g.touch(2_u64, Phase::Move, 10_f32, 40_f32, 1.05)
    g.touch(2_u64, Phase::End, 10_f32, 40_f32, 1.1)
    g.sample(1.1)
    g.taps.should be_empty

    g.touch(3_u64, Phase::Begin, 0_f32, 0_f32, 2.0)
    g.touch(3_u64, Phase::Move, -30_f32, 0_f32, 2.01)
    g.sample(2.02)
    g.swiping?.should be_true
    g.touch(3_u64, Phase::Cancel, -30_f32, 0_f32, 2.03)
    g.sample(2.04)
    g.swiping?.should be_false
    g.swipe_ended?.should be_true
  end

  it "feeds named actions and clears everything on cancel" do
    g = Garnet::Input::TouchGestures.new(threshold: 10_f32, length: 100_f32, min_hold: 0.0, device: 9)
    actions = Garnet::Input::Actions.new
    actions.bind_axis(:swing, analog: [Garnet::Input::Analog.new(g.swipe_axis)])
    actions.bind(:swing_left, [g.swipe_left])
    actions.bind(:swing_right, [g.swipe_right])
    actions.bind(:tap, [g.tap_control])
    g.touch(1_u64, Phase::Begin, 0_f32, 0_f32, 0.0)
    g.touch(1_u64, Phase::Move, 60_f32, 0_f32, 0.05)
    g.touch(2_u64, Phase::Begin, 300_f32, 300_f32, 0.05)
    g.touch(2_u64, Phase::End, 300_f32, 300_f32, 0.06)
    g.sample(0.07)
    g.feed(actions)
    actions.tick
    actions.axis(:swing).should be_close(0.6_f32, 1e-6)
    actions.pressed?(:swing_right).should be_true
    actions.held?(:swing_left).should be_false
    actions.pressed?(:tap).should be_true
    actions.held?(:tap).should be_false

    g.cancel
    g.swipe_ended?.should be_true
    g.feed(actions)
    actions.tick
    actions.axis(:swing).should eq(0_f32)
    actions.released?(:swing_right).should be_true
    g.touch(1_u64, Phase::End, 60_f32, 0_f32, 0.2)
    g.sample(0.2)
    g.swiping?.should be_false
    g.taps.should be_empty
  end

  it "validates its tuning" do
    expect_raises(ArgumentError) { Garnet::Input::TouchGestures.new(threshold: 0_f32) }
    expect_raises(ArgumentError) { Garnet::Input::TouchGestures.new(threshold: 50_f32, length: 20_f32) }
    expect_raises(ArgumentError) { Garnet::Input::TouchGestures.new(bias: 0.5_f32) }
  end
end

describe Garnet::Input::Tilt do
  it "maps device gravity into screen coordinates for each interface orientation" do
    # Upright in each orientation, gravity points down the screen.
    Garnet::Input::Tilt.screen_gravity(0_f32, -1_f32, Orientation::Portrait).should eq({0_f32, -1_f32})
    Garnet::Input::Tilt.screen_gravity(0_f32, 1_f32, Orientation::PortraitUpsideDown).should eq({0_f32, -1_f32})
    Garnet::Input::Tilt.screen_gravity(1_f32, 0_f32, Orientation::LandscapeLeft).should eq({0_f32, -1_f32})
    Garnet::Input::Tilt.screen_gravity(-1_f32, 0_f32, Orientation::LandscapeRight).should eq({0_f32, -1_f32})
  end

  it "steers right when the device rolls clockwise, from a calibrated centre with a dead zone" do
    tilt = Garnet::Input::Tilt.new(range: 0.5_f32, deadzone: 0.1_f32)
    # Landscape right (home edge on the right) rolled clockwise by 0.25 rad:
    # screen gravity is (sin, -cos), so device gravity is (-cos, -sin).
    a = 0.25
    x, y = -::Math.cos(a).to_f32, -::Math.sin(a).to_f32
    Garnet::Input::Tilt.roll(x, y, Orientation::LandscapeRight).should be_close(0.25_f32, 1e-5)
    tilt.value(x, y, Orientation::LandscapeRight).should be_close((0.5_f32 - 0.1_f32) / 0.9_f32, 1e-5)
    tilt.value(x, -y, Orientation::LandscapeRight).should be_close(-(0.5_f32 - 0.1_f32) / 0.9_f32, 1e-5)
    tilt.value(-1_f32, -0.02_f32, Orientation::LandscapeRight).should eq(0_f32)
    tilt.value(-0.5_f32, -0.8_f32, Orientation::LandscapeRight).should eq(1_f32)

    tilt.calibrate(x, y, Orientation::LandscapeRight)
    tilt.center.should be_close(0.25_f32, 1e-5)
    tilt.value(x, y, Orientation::LandscapeRight).should eq(0_f32)
    tilt.value(-1_f32, 0_f32, Orientation::LandscapeRight).should be_close(-(0.5_f32 - 0.1_f32) / 0.9_f32, 1e-5)
  end

  it "wraps around the half turn and fades out when the screen lies flat" do
    tilt = Garnet::Input::Tilt.new(range: 0.5_f32, deadzone: 0_f32, flat: 0.4_f32)
    tilt.calibrate(0_f32, 1_f32, Orientation::Portrait)
    tilt.value(-0.1_f32, 1_f32, Orientation::Portrait).abs.should be < 0.25_f32
    tilt.value(0.3_f32, -0.05_f32, Orientation::Portrait).should_not eq(0_f32)
    tilt.value(0.05_f32, -0.05_f32, Orientation::Portrait).should eq(0_f32)
    tilt.calibrate(0.01_f32, 0.01_f32, Orientation::Portrait)
    tilt.center.should be_close(::Math::PI.to_f32, 1e-5)
    expect_raises(ArgumentError) { tilt.range = 0_f32 }
  end

  it "applies a response curve that softens small tilts but keeps full lock" do
    tilt = Garnet::Input::Tilt.new(range: 0.5_f32, deadzone: 0_f32, curve: 2_f32)
    roll = ->(a : Float64) { {-::Math.cos(a).to_f32, -::Math.sin(a).to_f32} }
    x, y = roll.call(0.25)
    tilt.value(x, y, Orientation::LandscapeRight).should be_close(0.25_f32, 1e-4)
    x, y = roll.call(-0.25)
    tilt.value(x, y, Orientation::LandscapeRight).should be_close(-0.25_f32, 1e-4)
    x, y = roll.call(0.6)
    tilt.value(x, y, Orientation::LandscapeRight).should eq(1_f32)
    expect_raises(ArgumentError) { tilt.curve = 0_f32 }
  end

  it "feeds an analog action axis" do
    tilt = Garnet::Input::Tilt.new(range: 0.5_f32, deadzone: 0_f32)
    actions = Garnet::Input::Actions.new
    control = Garnet::Input::Control.new(:axis, 0, 5)
    actions.bind_axis(:steer, analog: [Garnet::Input::Analog.new(control)])
    tilt.feed(actions, control, -::Math.cos(0.1).to_f32, -::Math.sin(0.1).to_f32, Orientation::LandscapeRight)
    actions.tick
    actions.axis(:steer).should be_close(0.2_f32, 1e-4)
  end
end
