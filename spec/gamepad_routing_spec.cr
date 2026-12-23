require "spec"
require "../src/garnet-input"

private alias I = Garnet::Input

it "requires both analog triggers to return to rest after focus or device changes" do
  actions = I::Actions.new
  actions.bind_axis(:left, analog: [I::Analog.new(I::Control.new(:axis, 4, 7))])
  actions.bind_axis(:right, analog: [I::Analog.new(I::Control.new(:axis, 5, 7))])
  pad = I::ActionGamepad.new(actions)
  held = I::GamepadSample.new(0_u16, StaticArray[0_f32, 0_f32, 0_f32, 0_f32, 1_f32, 1_f32])
  pad.sample(7, held)
  actions.tick
  {actions.axis(:left), actions.axis(:right)}.should eq({0_f32, 0_f32})
  pad.sample(7, I::GamepadSample::NEUTRAL)
  pad.sample(7, held)
  actions.tick
  {actions.axis(:left), actions.axis(:right)}.should eq({1_f32, 1_f32})
  pad.sample(7, held, focused: false)
  pad.sample(7, held)
  actions.tick
  {actions.axis(:left), actions.axis(:right)}.should eq({0_f32, 0_f32})
end

it "routes each physical press once and preserves a gameplay tap until the fixed tick" do
  actions = I::Actions.new
  actions.bind(:jump, [I::Control.new(:button, I::GamepadButton::A.value, 7)])
  actions.bind_axis(:x, analog: [I::Analog.new(I::Control.new(:axis, 0, 7))])
  menu = true
  clicks = 0
  pads = I::Gamepads(I::ActionGamepad).new do
    I::ActionGamepad.new(actions) do |_, pad|
      pad.claim(:a) { clicks += 1; menu }
    end
  end
  axes = StaticArray[1_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32]
  down = I::GamepadSample.new(1_u16, axes)
  up = I::GamepadSample.new(0_u16, axes)
  pads.sample(7, down)
  pads.sample(7, up)
  pads.sample(7, down)
  pads[7].pressed?(:a).should be_false
  pads[7].held?(:a).should be_false
  menu = false
  pads.sample(7, down)
  pads.sample(7, up)
  actions.tick
  actions.pressed?(:jump).should be_false
  actions.axis(:x).should eq(1_f32)
  pads.sample(7, down)
  pads.disconnect(7)
  pads.sample(7, down)
  actions.tick
  actions.pressed?(:jump).should be_true
  actions.released?(:jump).should be_true
  actions.held?(:jump).should be_false
  pads.sample(7, up)
  pads.sample(7, down)
  pads.blur
  pads[7].connected?.should be_true
  actions.tick
  actions.axis(:x).should eq(0_f32)
  pads.sample(7, down)
  actions.tick
  actions.pressed?(:jump).should be_false
  clicks.should eq(3)
end

it "accepts routed raw transitions without recording a repeat as a new press" do
  actions = I::Actions.new
  key = I::Control.new(:key, 42)
  actions.bind(:jump, [key])
  actions.button(key, :press)
  actions.button(key, :repeat)
  actions.button(key, :release)
  actions.record_tick.buttons.should eq([{key, true}, {key, false}])
  actions.pressed?(:jump).should be_true
  actions.released?(:jump).should be_true
end

it "drops disconnected pad axes from recordings while preserving other device inputs" do
  actions = I::Actions.new
  pads = I::Gamepads(I::ActionGamepad).new { I::ActionGamepad.new(actions) }
  sample = I::GamepadSample.new(0_u16, StaticArray[1_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32])
  pads.sample(0, sample)
  pads.sample(1, sample)
  pads.disconnect(0)
  actions.record_tick.analog.keys.map(&.device).uniq.should eq([1])
end

it "captures held and new controls through menu dismissal until each returns to rest" do
  actions = I::Actions.new
  actions.bind(:jump, [I::Control.new(:button, 0, 7)])
  actions.bind_axis(:x, analog: [I::Analog.new(I::Control.new(:axis, 0, 7))])
  menu = false
  pad = I::ActionGamepad.new(actions) { |_, device| device.claim_all if menu }
  down = I::GamepadSample.new(1_u16, StaticArray[1_f32, 0_f32, 1_f32, 0_f32, 1_f32, 1_f32])
  pad.sample(7, I::GamepadSample::NEUTRAL)
  pad.sample(7, down)
  actions.tick
  actions.held?(:jump).should be_true
  menu = true
  2.times do
    pad.sample(7, down)
    actions.tick
    actions.held?(:jump).should be_false
    actions.axis(:x).should eq(0_f32)
    pad.look.should eq({0.0, 0.0})
    pad.triggers.should eq({0_f32, 0_f32})
    pad.right_trigger?.should be_false
    menu = false
  end
  pad.sample(7, I::GamepadSample.new(0_u16, StaticArray[0_f32, 0_f32, 1_f32, 0_f32, -1_f32, 1_f32]))
  pad.sample(7, down)
  actions.tick
  actions.pressed?(:jump).should be_true
  actions.axis(:x).should eq(1_f32)
  pad.look.should eq({0.0, 0.0})
  pad.triggers.should eq({1_f32, 0_f32})
  pad.sample(7, I::GamepadSample::NEUTRAL)
  pad.sample(7, down)
  pad.look.should eq({1.0, 0.0})
  pad.triggers.should eq({1_f32, 1_f32})
  pad.right_trigger?.should be_true
end
