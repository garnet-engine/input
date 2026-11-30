require "spec"
require "../src/garnet-input"

it "delivers a release to gameplay even after UI takes focus" do
  route = Garnet::Input::DigitalRoute(Symbol).new
  route.forward?(:jump, :press) { false }.should be_true
  route.forward?(:jump, :repeat) { true }.should be_false
  route.forward?(:jump, :release) { raise "Release should bypass UI" }.should be_true
  route.forward?(:confirm, :press) { true }.should be_false
  route.forward?(:confirm, :release) { false }.should be_false
end

it "replays fixed-tick presses, releases and axes from the same binding map" do
  key = Garnet::Input::Control.new(:key, 1)
  axis = Garnet::Input::Control.new(:axis, 1)
  live = Garnet::Input::Actions.new
  replay = Garnet::Input::Actions.new
  [live, replay].each do |actions|
    actions.bind(:jump, [key])
    actions.bind_axis(:walk, analog: [Garnet::Input::Analog.new(axis)])
  end
  live.button(key, true)
  live.analog(axis, 0.4_f32)
  first = live.record_tick
  live.button(key, false)
  live.release_device(0)
  second = live.record_tick
  tape = Garnet::Input::Tape.from_json(Garnet::Input::Tape.new([first, second]).to_json)
  replay.replay(tape[0])
  replay.pressed?(:jump).should be_true
  replay.axis(:walk).should eq(0.4_f32)
  replay.replay(tape[1])
  replay.released?(:jump).should be_true
  replay.axis(:walk).should eq(0_f32)
end
