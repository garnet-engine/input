require "spec"
require "../src/garnet-input"

describe Garnet::Input::Actions do
  it "consumes a tap between ticks and keeps held state until all bindings release" do
    actions = Garnet::Input::Actions.new
    left = Garnet::Input::Control.new(:key, 12)
    pad = Garnet::Input::Control.new(:button, 0, device: 1)
    actions.bind(:jump, [left, pad], buffer_ticks: 3)
    actions.button(left, true)
    actions.button(left, false)
    actions.tick
    actions.pressed?(:jump).should be_true
    actions.held?(:jump).should be_false
    actions.consume?(:jump).should be_true
    actions.consume?(:jump).should be_false

    actions.button(left, true)
    actions.button(pad, true)
    actions.tick
    actions.button(left, false)
    actions.tick
    actions.pressed?(:jump).should be_false
    actions.held?(:jump).should be_true
    actions.consume?(:jump).should be_true
    actions.release_device(1)
    actions.tick
    actions.held?(:jump).should be_false
    actions.released?(:jump).should be_true
  end

  it "combines remappable analog and digital axes with a rescaled dead zone and focus reset" do
    actions = Garnet::Input::Actions.new
    stick = Garnet::Input::Control.new(:axis, 0, 1)
    right = Garnet::Input::Control.new(:key, 12)
    up = Garnet::Input::Control.new(:key, 14)
    actions.bind_axis(:x, positive: [right], analog: [Garnet::Input::Analog.new(stick, deadzone: 0.25_f32)])
    actions.bind_axis(:y, positive: [up])
    actions.analog(stick, -0.625_f32)
    actions.tick
    actions.axis(:x).should be_close(-0.5_f32, 1e-6)
    actions.button(right, true)
    actions.button(up, true)
    actions.tick
    x, y = actions.axes(:x, :y)
    x.should be_close(y, 1e-6)
    (x*x + y*y).should be_close(1_f32, 1e-6)
    actions.reset
    actions.tick
    actions.axes(:x, :y).should eq({0_f32, 0_f32})
  end
end

describe "Garnet::Input::Actions shared keys and synthetic presses" do
  it "consumes a press for every action on the same key" do
    actions = Garnet::Input::Actions.new
    escape = Garnet::Input::Key::Escape.control
    actions.bind(:pause, [escape, Garnet::Input::Key::P.control])
    actions.bind(:cancel, [escape])
    actions.button(escape, true)
    actions.tick
    actions.pressed?(:cancel).should be_true
    actions.consume?(:pause).should be_true
    actions.pressed?(:pause).should be_true
    actions.pressed?(:cancel).should be_false
    actions.consume?(:cancel).should be_false
    actions.held?(:cancel).should be_true
    actions.tick
    actions.button(escape, false)
    actions.tick
    actions.released?(:cancel).should be_true
    actions.button(escape, true)
    actions.tick
    actions.pressed?(:cancel).should be_true # a new press is not blocked
  end

  it "does not let a consumed tap's buffered press reach other actions later" do
    actions = Garnet::Input::Actions.new
    escape = Garnet::Input::Key::Escape.control
    actions.bind(:pause, [escape], buffer_ticks: 4)
    actions.bind(:cancel, [escape], buffer_ticks: 4)
    actions.button(escape, true)
    actions.button(escape, false)
    actions.tick
    actions.consume?(:cancel).should be_true
    actions.tick
    actions.consume?(:pause).should be_false
  end

  it "presses an action for one tick from code" do
    actions = Garnet::Input::Actions.new
    actions.bind(:pulse, [Garnet::Input::Key::Q.control], buffer_ticks: 2)
    actions.press(:pulse)
    actions.pressed?(:pulse).should be_false
    actions.tick
    actions.pressed?(:pulse).should be_true
    actions.held?(:pulse).should be_true
    actions.tick
    actions.released?(:pulse).should be_true
    actions.held?(:pulse).should be_false
    actions.consume?(:pulse).should be_true
    actions.tick
    actions.released?(:pulse).should be_false
    expect_raises(ArgumentError) { actions.press(:missing) }
  end
end
