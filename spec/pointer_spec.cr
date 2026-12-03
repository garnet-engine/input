require "spec"
require "../src/garnet-input"

private alias I = Garnet::Input

private def moves_and_buttons(world : Garnet::World)
  seen = [] of I::Event
  world.schedule.add(:update) do |current, _|
    current.events(I::MouseMoveEvent) { |event| seen << event }
    current.events(I::MouseButtonEvent) { |event| seen << event }
    current.events(I::TouchEvent) { |event| seen << event }
  end
  seen
end

describe I::PointerInfo do
  it "clamps pen samples and reports stylus types" do
    pen = I::PointerInfo.pen(1.5, -120, Float64::NAN)
    pen.should eq(I::PointerInfo.new(:pen, 1_f32, -90_f32, 0_f32, true))
    pen.stylus?.should be_true
    I::PointerInfo.pen(0.5, eraser: true, in_range: false).type.eraser?.should be_true
    I::PointerInfo::MOUSE.stylus?.should be_false
    I::PointerInfo::TOUCH.pressure.should eq(1_f32)
    I::PointerInfo.new(:pen, 2_f32).valid?.should be_false
    I::PointerInfo.new(:pen, 2_f32, 100_f32).clamped.should eq(I::PointerInfo.new(:pen, 1_f32, 90_f32))
  end

  it "converts altitude and azimuth to tilt angles" do
    I::PointerInfo.tilt(::Math::PI / 2, 1.0).should eq({0_f32, 0_f32})
    x, y = I::PointerInfo.tilt(::Math::PI / 4, 0.0)
    x.should be_close(45, 1e-4)
    y.should be_close(0, 1e-4)
    x, y = I::PointerInfo.tilt(::Math::PI / 4, ::Math::PI / 2)
    x.should be_close(0, 1e-4)
    y.should be_close(45, 1e-4)
    x, _ = I::PointerInfo.tilt(::Math::PI / 3, ::Math::PI)
    x.should be_close(-30, 1e-4)
    x, y = I::PointerInfo.tilt(0.0, -::Math::PI / 2)
    x.should be_close(0, 1e-3)
    y.should be_close(-90, 1e-3)
    I::PointerInfo.tilt(Float64::NAN, 0).should eq({0_f32, 0_f32})
  end
end

describe I::Devices do
  it "gives the mouse pressure 1 while the left button is held" do
    devices = I::Devices.new
    devices.mouse_move(5, 5)
    devices.update
    devices.mouse.pressure.should eq(0_f32)
    devices.mouse.pointer_type.mouse?.should be_true
    devices.mouse.in_range?.should be_true
    devices.mouse_button(:left, :press)
    devices.mouse_move(6, 5)
    devices.update
    devices.mouse.pressure.should eq(1_f32)
    devices.mouse_button(:right, :press)
    devices.update
    devices.mouse.pressure.should eq(1_f32)
    devices.mouse_button(:left, :release)
    devices.update
    devices.mouse.pressure.should eq(0_f32)
  end

  it "keeps pen pressure and tilt on moves and buttons, through UI claims" do
    world = Garnet::World.new
    world.add_plugin(I::Plugin.new(tick_mode: :frame))
    devices = world.resource(I::Devices)
    offered = [] of I::Event
    devices.intercept do |event|
      offered << event
      event.is_a?(I::MouseButtonEvent)
    end
    seen = moves_and_buttons(world)
    pen = I::PointerInfo.pen(0.4, 10, -20)
    devices.mouse_move(10, 20, I::PointerInfo.pen(0, 10, -20))
    devices.mouse_button(:left, :press, pointer: pen)
    devices.mouse_move(10, 20, pen.copy_with(pressure: 0.7_f32))
    world.frame(0_f32)
    offered.map(&.as(I::MouseMoveEvent | I::MouseButtonEvent).pointer.pressure).should eq([0_f32, 0.4_f32, 0.7_f32])
    seen.size.should eq(2) # the claimed press stays with the UI
    second = seen.last.as(I::MouseMoveEvent)
    second.pointer.should eq(I::PointerInfo.pen(0.7, 10, -20))
    {second.dx, second.dy}.should eq({0_f32, 0_f32})
    devices.mouse.pointer_type.pen?.should be_true
    devices.mouse.pressure.should eq(0.7_f32)
    {devices.mouse.tilt_x, devices.mouse.tilt_y}.should eq({10_f32, -20_f32})

    devices.mouse_move(10, 20, I::PointerInfo.pen(in_range: false))
    world.frame(0_f32)
    devices.mouse.in_range?.should be_false
  end

  it "drops a pen's pressure when focus is lost mid-stroke" do
    devices = I::Devices.new
    pen = I::PointerInfo.pen(0.6)
    devices.mouse_move(1, 1, pen)
    devices.mouse_button(:left, :press, pointer: pen)
    devices.update
    released = [] of I::Event
    devices.focus(false)
    devices.update { |event| released << event }
    button = released.compact_map(&.as?(I::MouseButtonEvent)).first
    button.pointer.should eq(I::PointerInfo.pen(0))
    devices.mouse.pressure.should eq(0_f32)
  end

  it "keeps a stylus touch's force and tilt on the contact" do
    devices = I::Devices.new
    pencil = I::PointerInfo.pen(0.3, 5, 5)
    devices.touch(7, :begin, 1, 2, pencil)
    devices.update
    (devices.touches[7]? || fail "no touch").pointer.should eq(pencil)
    devices.touch(7, :move, 2, 2, pencil.copy_with(pressure: 0.9_f32))
    devices.update
    (devices.touches[7]? || fail "no touch").pointer.pressure.should eq(0.9_f32)
    devices.touch(7, :end, 2, 2, pencil.copy_with(pressure: 0_f32))
    devices.update
    devices.touches.ended.first.pointer.pressure.should eq(0_f32)
    devices.touch(8, :begin, 0, 0)
    devices.update
    (devices.touches[8]? || fail "no touch").pointer.should eq(I::PointerInfo::TOUCH)
  end
end

describe I::Tape do
  it "scripts pen strokes and round-trips pointer info through JSON" do
    tape = I::Tape.build do |script|
      script.pen(10, 10).wait
      script.pen_down(12, 10, 0.5, tilt_x: 30).wait
      script.pen(14, 10, 0.8, tilt_x: 30).wait
      script.pen_up(14, 10).wait
      script.pen(14, 10, in_range: false).wait
      script.touch(1, :begin, 5, 5, I::PointerInfo.pen(0.2)).wait
      script.click(3, 3)
    end
    copy = I::Tape.from_json(tape.to_json)
    copy.map(&.events).should eq(tape.map(&.events))

    world = Garnet::World.new
    plugin = world.add_plugin(I::Plugin.new(tick_mode: :frame))
    seen = moves_and_buttons(world)
    plugin.replay(copy)
    (copy.size + 1).times { world.frame(0_f32) }
    pressures = seen.map do |event|
      case event
      when I::MouseMoveEvent, I::MouseButtonEvent then event.pointer.pressure
      when I::TouchEvent                          then event.pointer.pressure
      else                                             -1_f32
      end
    end
    pressures.should eq([0_f32, 0.5_f32, 0.5_f32, 0.8_f32, 0_f32, 0_f32, 0_f32, 0.2_f32, 0_f32, 1_f32, 1_f32, 0_f32])
    types = seen.compact_map { |event| event.as?(I::MouseMoveEvent).try(&.pointer.type) }
    types.should eq([:pen, :pen, :pen, :pen, :pen, :mouse, :mouse] of I::PointerType)
    seen.compact_map { |event| event.as?(I::MouseMoveEvent) }[4].pointer.in_range?.should be_false
  end

  it "reads tapes written before pointer info" do
    json = %({"version":2,"frames":1,"changes":[{"at":0,"events":[["move",1,2],["button",0,0,0,1,2],["touch",3,0,4,5]]}]})
    events = I::Tape.from_json(json)[0].events
    events[0].as(I::MouseMoveEvent).pointer.should eq(I::PointerInfo::MOUSE)
    events[1].as(I::MouseButtonEvent).pointer.should eq(I::PointerInfo::MOUSE)
    events[2].as(I::TouchEvent).pointer.should eq(I::PointerInfo::TOUCH)
  end
end
