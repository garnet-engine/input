require "spec"
require "../src/garnet-input"

describe Garnet::Input::Gamepads do
  it "assigns a device to one seat and clears the assignment on disconnect" do
    pads = Garnet::Input::Gamepads(Garnet::Input::Gamepad).new { Garnet::Input::Gamepad.new }
    sample = Garnet::Input::GamepadSample.new(0_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32])
    pads.poll({3 => sample}, focused: true)
    pads.assign(3, 1).should be_true
    pads.assign(3, 2).should be_false
    pads.device(1).should eq(3)
    pads.disconnect(3)
    pads.poll({3 => sample}, focused: true)
    pads.device(1).should be_nil
  end

  it "requires a fresh release before a held trigger can act after focus returns" do
    pad = Garnet::Input::Gamepad.new
    neutral = Garnet::Input::GamepadSample.new(0_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32])
    held = Garnet::Input::GamepadSample.new(1_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, 1_f32])
    pad.sample(3, neutral)
    pad.sample(3, held)
    pad.pressed?(0).should be_true
    pad.held?(Garnet::Input::GamepadButton::A).should be_true
    pad.triggers.should eq({0_f32, 1_f32})
    pad.right_trigger?.should be_true
    pad.sample(3, held, focused: false)
    pad.sample(3, held)
    pad.pressed?(0).should be_false
    pad.held?(Garnet::Input::GamepadButton::A).should be_false
    pad.right_trigger?.should be_false
    pad.sample(3, neutral)
    pad.sample(3, held)
    pad.right_trigger?.should be_true
  end
end

it "reports a replaced native device and releases its seat even if it polls as connected" do
  pads = Garnet::Input::Gamepads(Garnet::Input::Gamepad).new { Garnet::Input::Gamepad.new }
  neutral = Garnet::Input::GamepadSample.new(0_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32])
  held = Garnet::Input::GamepadSample.new(1_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, 1_f32])
  events = [] of Tuple(Int32, Bool)
  pads.poll({3 => neutral}, generations: {3 => 0_u64})
  pads.assign(3, 1).should be_true
  pads.poll({3 => held}, generations: {3 => 1_u64})
  pads.drain_connections { |id, connected| events << {id, connected} }
  events.should eq([{3, true}, {3, false}, {3, true}])
  pads[3].pressed?(Garnet::Input::GamepadButton::A).should be_false
  pads[3].right_trigger?.should be_false
  pads.device(1).should be_nil
end
