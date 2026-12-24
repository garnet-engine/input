require "spec"
require "../src/garnet-input"

private alias I = Garnet::Input

private def replay_world(tape : I::Tape)
  world = Garnet::World.new
  plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
  plugin.replay(tape)
  {world, plugin}
end

private def events_of(world : Garnet::World)
  seen = [] of I::Event
  world.schedule.add(:update) do |w, _|
    w.events(I::KeyEvent) { |event| seen << event }
    w.events(I::MouseButtonEvent) { |event| seen << event }
    w.events(I::MouseMoveEvent) { |event| seen << event }
    w.events(I::ScrollEvent) { |event| seen << event }
    w.events(I::TextEvent) { |event| seen << event }
    w.events(I::TouchEvent) { |event| seen << event }
  end
  seen
end

describe I::Tape do
  it "replays scripted touches, pointer moves, clicks at positions, scrolling and text" do
    tape = I::Tape.build do |script|
      script.touch(1, :begin, 10, 20).wait
      script.touch(1, :move, 30, 20).wait
      script.touch(1, :end, 30, 25).wait
      script.pointer(50, 60).wait
      script.click(120, 48)
      script.scroll(0, 2).wait
      script.text("48").text('1').wait
    end
    world, plugin = replay_world(tape)
    devices = plugin.devices
    began = [] of Float32
    clicks = [] of Tuple(Float32, Float32)
    world.schedule.add(:update) do |w, _|
      devices.touches.began.each { |touch| began << touch.x }
      w.events(I::MouseButtonEvent) { |event| clicks << {event.x, event.y} if event.transition.press? }
    end
    world.frame(0_f32)
    devices.touches.size.should eq(1)
    world.frame(0_f32)
    devices.touches[1_u64]?.not_nil!.x.should eq(30)
    world.frame(0_f32)
    devices.touches.ended.map(&.y).should eq([25_f32])
    world.frame(0_f32)
    devices.mouse.position.should eq(Garnet::Math::Vec2.new(50, 60))
    world.frame(0_f32)
    devices.mouse.pressed?(I::MouseButton::Left).should be_true
    world.frame(0_f32)
    devices.mouse.released?(I::MouseButton::Left).should be_true
    devices.mouse.wheel_y.should eq(2)
    world.frame(0_f32)
    devices.text.should eq("481")
    began.should eq([10_f32])
    clicks.should eq([{120_f32, 48_f32}])
  end

  it "records pointer, touch, text and modified keys and replays them identically" do
    world = Garnet::World.new
    plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
    devices = plugin.devices
    live = events_of(world)
    plugin.record
    devices.mouse_move(40, 30)
    world.frame(0_f32)
    devices.mouse_move(44, 31)
    devices.mouse_button(:left, :press)
    devices.key(:v, :press, I::Modifiers::Control)
    world.frame(0_f32)
    devices.mouse_button(:left, :release)
    devices.scroll(1, -1)
    devices.text("é")
    devices.touch(9, :begin, 5, 6)
    world.frame(0_f32)
    devices.touch(9, :end, 7, 6)
    devices.key(:v, :release, I::Modifiers::Control)
    world.frame(0_f32)
    tape = I::Tape.from_json(plugin.recording.not_nil!.to_json)
    tape.size.should eq(4)

    other, _ = replay_world(tape)
    replayed = events_of(other)
    4.times { other.frame(0_f32) }
    replayed.should eq(live)
    live.compact_map(&.as?(I::MouseButtonEvent)).map { |event| {event.x, event.y} }.should eq([{44_f32, 31_f32}, {44_f32, 31_f32}])
    live.compact_map(&.as?(I::KeyEvent)).first.modifiers.should eq(I::Modifiers::Control)
  end

  it "replays a click at its recorded position even without the moves that led there" do
    tick = I::Tick.new([] of Tuple(I::Control, Bool), {} of I::Control => Float32,
      [I::MouseButtonEvent.new(:left, :press, 70_f32, 80_f32)] of I::Event)
    world, plugin = replay_world(I::Tape.new([tick]))
    positions = [] of Tuple(Float32, Float32)
    world.schedule.add(:update) { |w, _| w.events(I::MouseButtonEvent) { |event| positions << {event.x, event.y} } }
    world.frame(0_f32)
    positions.should eq([{70_f32, 80_f32}])
    plugin.devices.mouse.held?(I::MouseButton::Left).should be_true
  end

  it "stores only per-frame changes and still reads version 1 tapes" do
    tape = I::Tape.build do |script|
      script.stick(0, move_x: 0.5).wait(500)
      script.press(:space).wait(500)
    end
    json = tape.to_json
    JSON.parse(json)["version"].should eq(2)
    JSON.parse(json)["changes"].as_a.size.should eq(2)
    json.bytesize.should be < 400
    copy = I::Tape.from_json(json)
    copy.size.should eq(1000)
    copy[999].analog[I::Control.new(:axis, 0, 0)].should eq(0.5_f32)
    copy[500].events.should eq([I::KeyEvent.new(I::Key::Space, :press)] of I::Event)

    old = %({"version":1,"ticks":[{"buttons":[[{"kind":"key","id":32,"device":0},true]],"analog":[[{"kind":"axis","id":0,"device":0},0.25]]},{"buttons":[],"analog":[]}]})
    legacy = I::Tape.from_json(old)
    legacy.size.should eq(2)
    legacy[0].buttons.should eq([{I::Key::Space.control(0), true}])
    legacy[0].analog[I::Control.new(:axis, 0, 0)].should eq(0.25_f32)
    legacy[1].analog.empty?.should be_true
    world, _ = replay_world(legacy)
    world.frame(0_f32)
    world.resource(I::Actions).pressed?(:confirm).should be_true
  end

  it "records pad sticks as changes and clears a pad that disconnects" do
    tape = I::Tape.build do |script|
      script.stick(3, move_x: 1).wait(3)
      script.disconnect(3).wait
    end
    copy = I::Tape.from_json(tape.to_json)
    copy[2].analog.size.should eq(6)
    copy[3].analog.empty?.should be_true
  end

  it "scripts stick readings past the gamepad dead zone" do
    tape = I::Tape.build { |script| script.analog(0, move_x: 0.5, look_y: -0.25).wait }
    world, plugin = replay_world(tape)
    world.frame(0_f32)
    pad = plugin.devices.gamepads[0]
    pad.move[0].should be_close(0.5, 1e-5)
    pad.look[1].should be_close(0.25, 1e-5) # gamepad look Y points up
    world.resource(I::Actions).axis(:move_x).should be_close(0.5_f32, 1e-5)
    x, y = I::GamepadSample.reading(0.3, 0.4).reading(0)
    x.should be_close(0.3_f32, 1e-6)
    y.should be_close(0.4_f32, 1e-6)
  end

  it "offers replayed input to interceptors exactly like live input" do
    claims = [] of I::Key
    [true, false].each do |replaying|
      world = Garnet::World.new
      plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
      plugin.devices.intercept do |event|
        event.is_a?(I::KeyEvent) && event.key.tab?.tap { |claimed| claims << event.key if claimed && event.transition.press? }
      end
      if replaying
        plugin.replay(I::Tape.build { |script| script.press(:tab).press(:enter).wait })
      else
        plugin.devices.key(:tab, :press)
        plugin.devices.key(:enter, :press)
      end
      world.frame(0_f32)
      plugin.devices.keyboard.held?(I::Key::Tab).should be_false
      plugin.devices.keyboard.held?(I::Key::Enter).should be_true
    end
    claims.should eq([I::Key::Tab, I::Key::Tab])
  end
end

it "replays marked text to interceptors without emitting draft text to gameplay" do
  world = Garnet::World.new
  plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
  events = events_of(world)
  plugin.record
  devices = plugin.devices
  devices.text_preedit("に")
  devices.text_preedit("にほん")
  devices.text_preedit("")
  devices.text("日本")
  world.frame(0_f32)
  events.should eq([I::TextEvent.new("日本")])
  devices.text.should eq("日本")

  replay, playback = replay_world(I::Tape.from_json(plugin.recording.not_nil!.to_json))
  previews = [] of String
  playback.devices.intercept do |event|
    previews << event.text if event.is_a?(I::TextEvent) && event.preedit
    false
  end
  replay.frame(0_f32)
  previews.should eq(["に", "にほん", ""])
  playback.devices.text.should eq("日本")
ensure
  world.try &.close
  replay.try &.close
end
