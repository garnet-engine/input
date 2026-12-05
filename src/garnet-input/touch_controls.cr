require "garnet-math/rect"

module Garnet::Input
  # Cardinal direction for discrete swipe/flick recognition.
  enum SwipeDirection
    Left
    Right
    Up
    Down
  end

  # Recognizes multi-touch gestures from raw touches: taps, double-taps,
  # long-presses, 4-way swipes, two-finger pinch/zoom, two-finger rotation,
  # and two-finger pan.
  class MultiTouchGestures
    private class Contact
      getter start_x : Float32
      getter start_y : Float32
      getter started : Float64
      property x : Float32
      property y : Float32
      property? moved_far = false
      property? long_pressed = false

      def initialize(@start_x : Float32, @start_y : Float32, @started : Float64)
        @x = @start_x
        @y = @start_y
      end
    end

    getter tap_slop : Float32
    getter tap_seconds : Float64
    getter double_tap_seconds : Float64
    getter double_tap_slop : Float32
    getter long_press_seconds : Float64
    getter swipe_threshold : Float32

    getter taps = [] of TouchGestures::Tap
    getter double_taps = [] of TouchGestures::Tap
    getter long_presses = [] of TouchGestures::Tap
    getter swipes = [] of Tuple(SwipeDirection, Float32, Float32)
    getter? pinching = false
    getter pinch_scale = 1_f32
    getter pinch_delta = 1_f32
    getter rotation = 0_f32
    getter rotation_delta = 0_f32
    getter pan_delta = {0_f32, 0_f32}
    getter centroid : Tuple(Float32, Float32)? = nil

    @contacts = {} of UInt64 => Contact
    @pending_taps = [] of TouchGestures::Tap
    @pending_double_taps = [] of TouchGestures::Tap
    @pending_swipes = [] of Tuple(SwipeDirection, Float32, Float32)
    @last_tap : Tuple(Float64, Float32, Float32)? = nil
    @two_finger_active = false
    @prev_distance = 0_f32
    @prev_angle = 0_f32
    @prev_centroid = {0_f32, 0_f32}

    def initialize(*, @tap_slop : Float32 = 14_f32, @tap_seconds : Float64 = 0.35,
                   @double_tap_seconds : Float64 = 0.35, @double_tap_slop : Float32 = 36_f32,
                   @long_press_seconds : Float64 = 0.5, @swipe_threshold : Float32 = 40_f32)
    end

    def active_contacts : Int32
      @contacts.size
    end

    def touch(id : UInt64, phase : TouchPhase, x : Number, y : Number, time : Float64) : Nil
      px, py = x.to_f32, y.to_f32
      case phase
      in .begin?
        @contacts[id] = Contact.new(px, py, time)
      in .move?
        contact = @contacts[id]? || return
        contact.x, contact.y = px, py
        dx, dy = px - contact.start_x, py - contact.start_y
        contact.moved_far = true if dx * dx + dy * dy > @tap_slop * @tap_slop
      in .end?
        contact = @contacts.delete(id) || return
        contact.x, contact.y = px, py
        classify_release(id, contact, time)
      in .cancel?
        @contacts.delete(id)
      end
    end

    # Advances gesture outputs for the current frame at *time* seconds.
    def sample(time : Float64) : Nil
      @taps = @pending_taps
      @pending_taps = [] of TouchGestures::Tap
      @double_taps = @pending_double_taps
      @pending_double_taps = [] of TouchGestures::Tap
      @swipes = @pending_swipes
      @pending_swipes = [] of Tuple(SwipeDirection, Float32, Float32)
      @long_presses = [] of TouchGestures::Tap

      if @contacts.size == 1
        @contacts.each do |id, contact|
          if !contact.moved_far? && !contact.long_pressed? && time - contact.started >= @long_press_seconds
            contact.long_pressed = true
            @long_presses << TouchGestures::Tap.new(id, contact.x, contact.y)
          end
        end
      end

      sample_two_finger
    end

    def cancel : Nil
      @contacts.clear
      @pending_taps.clear
      @pending_double_taps.clear
      @pending_swipes.clear
      @taps = [] of TouchGestures::Tap
      @double_taps = [] of TouchGestures::Tap
      @long_presses = [] of TouchGestures::Tap
      @swipes = [] of Tuple(SwipeDirection, Float32, Float32)
      reset_two_finger
    end

    private def classify_release(id : UInt64, contact : Contact, time : Float64) : Nil
      return if @two_finger_active || contact.long_pressed?
      dx = contact.x - contact.start_x
      dy = contact.y - contact.start_y
      if !contact.moved_far? && time - contact.started <= @tap_seconds
        record_tap(TouchGestures::Tap.new(id, contact.x, contact.y), time)
      elsif dx * dx + dy * dy >= @swipe_threshold * @swipe_threshold
        @pending_swipes << {swipe_direction(dx, dy), dx, dy}
      end
    end

    private def record_tap(tap : TouchGestures::Tap, time : Float64) : Nil
      @pending_taps << tap
      if prev = @last_tap
        dt = time - prev[0]
        ddx, ddy = tap.x - prev[1], tap.y - prev[2]
        if dt <= @double_tap_seconds && ddx * ddx + ddy * ddy <= @double_tap_slop * @double_tap_slop
          @pending_double_taps << tap
          @last_tap = nil
          return
        end
      end
      @last_tap = {time, tap.x, tap.y}
    end

    private def swipe_direction(dx : Float32, dy : Float32) : SwipeDirection
      if dx.abs >= dy.abs
        dx >= 0 ? SwipeDirection::Right : SwipeDirection::Left
      else
        dy >= 0 ? SwipeDirection::Down : SwipeDirection::Up
      end
    end

    private def sample_two_finger : Nil
      if @contacts.size < 2
        reset_two_finger
        return
      end
      iter = @contacts.each_value
      first = iter.next.as(Contact)
      second = iter.next.as(Contact)
      cx = (first.x + second.x) * 0.5_f32
      cy = (first.y + second.y) * 0.5_f32
      dx = second.x - first.x
      dy = second.y - first.y
      distance = ::Math.hypot(dx.to_f64, dy.to_f64).to_f32
      angle = ::Math.atan2(dy.to_f64, dx.to_f64).to_f32
      @centroid = {cx, cy}

      if !@two_finger_active
        @two_finger_active = true
        @pinching = true
        @pinch_scale = 1_f32
        @pinch_delta = 1_f32
        @rotation = 0_f32
        @rotation_delta = 0_f32
        @pan_delta = {0_f32, 0_f32}
      else
        @pinch_delta = @prev_distance > 1e-4_f32 && distance > 1e-4_f32 ? distance / @prev_distance : 1_f32
        @pinch_scale *= @pinch_delta
        delta_angle = wrap_angle(angle - @prev_angle)
        @rotation_delta = delta_angle
        @rotation += delta_angle
        @pan_delta = {cx - @prev_centroid[0], cy - @prev_centroid[1]}
      end

      @prev_distance = distance
      @prev_angle = angle
      @prev_centroid = {cx, cy}
    end

    private def reset_two_finger : Nil
      @two_finger_active = false
      @pinching = false
      @pinch_scale = 1_f32
      @pinch_delta = 1_f32
      @rotation = 0_f32
      @rotation_delta = 0_f32
      @pan_delta = {0_f32, 0_f32}
      @centroid = nil
    end

    private def wrap_angle(angle : Float32) : Float32
      pi = ::Math::PI.to_f32
      a = angle
      while a > pi
        a -= 2_f32 * pi
      end
      while a < -pi
        a += 2_f32 * pi
      end
      a
    end
  end

  # On-screen virtual analog thumbstick for touch devices.
  #
  # When `floating` is true, touching anywhere inside `#bounds` centers the stick
  # at the touch-down point so thumbs don't have to hit a tiny static target.
  class VirtualStick
    getter bounds : Garnet::Math::Rect
    getter radius : Float32
    getter deadzone : Float32
    getter? floating : Bool
    getter axis_x : Control
    getter axis_y : Control
    getter value = {0_f32, 0_f32}
    getter base : Tuple(Float32, Float32)
    getter thumb : Tuple(Float32, Float32)
    @owner : UInt64? = nil
    @rest_center : Tuple(Float32, Float32)

    def initialize(@bounds : Garnet::Math::Rect, *, @radius : Float32 = 64_f32, @deadzone : Float32 = 0.15_f32,
                   @floating : Bool = true, axis_x : Control = Control.new(:axis, GamepadAxis::MoveX.value, ANY_DEVICE),
                   axis_y : Control = Control.new(:axis, GamepadAxis::MoveY.value, ANY_DEVICE))
      raise ArgumentError.new("VirtualStick radius must be positive") unless @radius.finite? && @radius > 0
      raise ArgumentError.new("VirtualStick deadzone must be in 0...1") unless @deadzone.finite? && 0 <= @deadzone < 1
      @axis_x = axis_x
      @axis_y = axis_y
      @rest_center = {@bounds.x + @bounds.width * 0.5_f32, @bounds.y + @bounds.height * 0.5_f32}
      @base = @rest_center
      @thumb = @rest_center
    end

    def active? : Bool
      !@owner.nil?
    end

    def vec2 : Garnet::Math::Vec2
      Garnet::Math::Vec2.new(@value[0], @value[1])
    end

    def handle_touch(id : UInt64, phase : TouchPhase, x : Float32, y : Float32) : Bool
      case phase
      in .begin?
        return false if @owner || !contains?(x, y)
        @owner = id
        @base = @floating ? {x, y} : @rest_center
        update_thumb(x, y)
        true
      in .move?
        return false unless @owner == id
        update_thumb(x, y)
        true
      in .end?, .cancel?
        return false unless @owner == id
        reset
        true
      end
    end

    def reset : Nil
      @owner = nil
      @base = @rest_center
      @thumb = @rest_center
      @value = {0_f32, 0_f32}
    end

    def feed(actions : Actions) : Nil
      actions.analog(@axis_x, @value[0])
      actions.analog(@axis_y, @value[1])
    end

    private def contains?(x : Float32, y : Float32) : Bool
      x >= @bounds.x && x <= @bounds.x + @bounds.width && y >= @bounds.y && y <= @bounds.y + @bounds.height
    end

    private def update_thumb(x : Float32, y : Float32) : Nil
      dx = x - @base[0]
      dy = y - @base[1]
      dist = ::Math.hypot(dx.to_f64, dy.to_f64).to_f32
      clamped = {dist, @radius}.min
      if dist > 1e-4_f32
        nx = dx / dist
        ny = dy / dist
        @thumb = {@base[0] + nx * clamped, @base[1] + ny * clamped}
        norm = clamped / @radius
        if norm > @deadzone
          strength = (norm - @deadzone) / (1_f32 - @deadzone)
          @value = {nx * strength, ny * strength}
        else
          @value = {0_f32, 0_f32}
        end
      else
        @thumb = @base
        @value = {0_f32, 0_f32}
      end
    end
  end

  # On-screen virtual 4-way or 8-way D-pad for touch devices.
  class VirtualDPad
    getter center : Tuple(Float32, Float32)
    getter radius : Float32
    getter deadzone : Float32
    getter? eight_way : Bool
    getter up_control : Control
    getter down_control : Control
    getter left_control : Control
    getter right_control : Control
    getter? up = false
    getter? down = false
    getter? left = false
    getter? right = false
    @owner : UInt64? = nil

    def initialize(@center : Tuple(Float32, Float32), *, @radius : Float32 = 64_f32, @deadzone : Float32 = 0.25_f32,
                   @eight_way : Bool = true,
                   @up_control : Control = Control.new(:button, GamepadButton::DpadUp.value, ANY_DEVICE),
                   @down_control : Control = Control.new(:button, GamepadButton::DpadDown.value, ANY_DEVICE),
                   @left_control : Control = Control.new(:button, GamepadButton::DpadLeft.value, ANY_DEVICE),
                   @right_control : Control = Control.new(:button, GamepadButton::DpadRight.value, ANY_DEVICE))
      raise ArgumentError.new("VirtualDPad radius must be positive") unless @radius.finite? && @radius > 0
    end

    def active? : Bool
      !@owner.nil?
    end

    def value : Tuple(Float32, Float32)
      x = (@right ? 1_f32 : 0_f32) - (@left ? 1_f32 : 0_f32)
      y = (@down ? 1_f32 : 0_f32) - (@up ? 1_f32 : 0_f32)
      {x, y}
    end

    def handle_touch(id : UInt64, phase : TouchPhase, x : Float32, y : Float32) : Bool
      case phase
      in .begin?
        return false if @owner || !hit?(x, y)
        @owner = id
        update_directions(x, y)
        true
      in .move?
        return false unless @owner == id
        update_directions(x, y)
        true
      in .end?, .cancel?
        return false unless @owner == id
        reset
        true
      end
    end

    def reset : Nil
      @owner = nil
      @up = @down = @left = @right = false
    end

    def feed(actions : Actions) : Nil
      actions.button(@up_control, @up)
      actions.button(@down_control, @down)
      actions.button(@left_control, @left)
      actions.button(@right_control, @right)
    end

    private def hit?(x : Float32, y : Float32) : Bool
      dx = x - @center[0]
      dy = y - @center[1]
      dx * dx + dy * dy <= @radius * @radius
    end

    private def update_directions(x : Float32, y : Float32) : Nil
      dx = (x - @center[0]) / @radius
      dy = (y - @center[1]) / @radius
      dist = ::Math.hypot(dx.to_f64, dy.to_f64).to_f32
      if dist < @deadzone
        @up = @down = @left = @right = false
        return
      end
      if @eight_way
        @left = dx < -@deadzone
        @right = dx > @deadzone
        @up = dy < -@deadzone
        @down = dy > @deadzone
      elsif dx.abs >= dy.abs
        @left = dx < 0
        @right = dx >= 0
        @up = @down = false
      else
        @up = dy < 0
        @down = dy >= 0
        @left = @right = false
      end
    end
  end

  # On-screen virtual touch button with circular or rectangular hit area.
  class VirtualButton
    getter name : Symbol
    getter control : Control
    getter bounds : Garnet::Math::Rect
    getter? circular : Bool
    getter? held = false
    getter? pressed = false
    getter? released = false
    @owner : UInt64? = nil
    @was_held = false

    def self.circle(name : Symbol, center_x : Number, center_y : Number, radius : Number, control : Control) : self
      r = radius.to_f32
      new(name, Garnet::Math::Rect.new(center_x.to_f32 - r, center_y.to_f32 - r, r * 2_f32, r * 2_f32), control, circular: true)
    end

    def initialize(@name : Symbol, @bounds : Garnet::Math::Rect, @control : Control, *, @circular : Bool = false)
    end

    def handle_touch(id : UInt64, phase : TouchPhase, x : Float32, y : Float32) : Bool
      case phase
      in .begin?
        return false if @owner || !hit?(x, y)
        @owner = id
        @held = true
        true
      in .move?
        @owner == id
      in .end?, .cancel?
        return false unless @owner == id
        @owner = nil
        @held = false
        true
      end
    end

    def sample : Nil
      @pressed = @held && !@was_held
      @released = !@held && @was_held
      @was_held = @held
    end

    def reset : Nil
      @owner = nil
      @held = false
      @was_held = false
      @pressed = false
      @released = false
    end

    def feed(actions : Actions) : Nil
      actions.button(@control, @held)
    end

    private def hit?(x : Float32, y : Float32) : Bool
      if @circular
        cx = @bounds.x + @bounds.width * 0.5_f32
        cy = @bounds.y + @bounds.height * 0.5_f32
        r = {@bounds.width, @bounds.height}.min * 0.5_f32
        dx = x - cx
        dy = y - cy
        dx * dx + dy * dy <= r * r
      else
        x >= @bounds.x && x <= @bounds.x + @bounds.width && y >= @bounds.y && y <= @bounds.y + @bounds.height
      end
    end
  end

  # Coordinates a HUD of on-screen virtual sticks, D-pads, and buttons across
  # simultaneous multi-touch contacts and feeds them into `Actions`.
  class VirtualControls
    getter sticks = [] of VirtualStick
    getter dpads = [] of VirtualDPad
    getter buttons = [] of VirtualButton

    def add(stick : VirtualStick) : self
      @sticks << stick
      self
    end

    def add(dpad : VirtualDPad) : self
      @dpads << dpad
      self
    end

    def add(button : VirtualButton) : self
      @buttons << button
      self
    end

    # Processes one touch event. Returns `true` if a virtual control claimed it.
    def touch(id : UInt64, phase : TouchPhase, x : Number, y : Number) : Bool
      px, py = x.to_f32, y.to_f32
      @buttons.each { |btn| return true if btn.handle_touch(id, phase, px, py) }
      @dpads.each { |pad| return true if pad.handle_touch(id, phase, px, py) }
      @sticks.each { |stick| return true if stick.handle_touch(id, phase, px, py) }
      false
    end

    # Installs an interceptor on *devices* so touches on virtual controls are
    # handled automatically and withheld from gameplay tap handlers.
    def attach(devices : Devices) : Interceptor
      devices.intercept do |event|
        case event
        when TouchEvent
          touch(event.id, event.phase, event.x, event.y)
        when FocusEvent
          reset unless event.focused
          false
        else
          false
        end
      end
    end

    # Updates button press/release edges and writes every virtual control into *actions*.
    def feed(actions : Actions) : Nil
      @buttons.each do |btn|
        btn.sample
        btn.feed(actions)
      end
      @dpads.each(&.feed(actions))
      @sticks.each(&.feed(actions))
    end

    def reset : Nil
      @buttons.each(&.reset)
      @dpads.each(&.reset)
      @sticks.each(&.reset)
    end
  end
end
