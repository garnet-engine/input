module Garnet::Input
  # `TouchPhase` (in keys.cr) gives the raw touch phases; its values match
  # `Garnet::IOS::TouchPhase` and the UI router.

  # Recognizes taps and a horizontal swipe-and-hold from raw touches.
  #
  # Feed every touch with `#touch`, using one clock in seconds for all calls,
  # then call `#sample` once per frame or fixed tick. Results read after a
  # sample stay stable until the next one:
  #
  # - `#swipe` is the held swipe's signed depth from -1 (left) to 1 (right):
  #   the finger's horizontal travel from where it touched down, divided by
  #   `length`. It is 0 when no swipe is held.
  # - `#swiping?`, `#swipe_began?` and `#swipe_ended?` follow the hold.
  #   Lifting the finger releases the swipe; a cancelled touch also releases it.
  # - `#taps` lists short touches that stayed within `tap_slop`.
  #
  # A touch becomes the swipe once it travels `threshold` horizontally and
  # its horizontal travel exceeds `bias` times its vertical travel. Only one
  # touch owns the swipe at a time; other touches can still tap. A swipe that
  # is lifted quickly stays held until it has lasted `min_hold` seconds and
  # has been reported by at least one sample, so a fast flick is never lost
  # between frames. Coordinates can be points or pixels as long as the
  # distances use the same unit.
  #
  # `#feed` writes the gesture into an `Actions` map through `swipe_axis`,
  # `swipe_left`, `swipe_right` and `tap_control`, so games can bind them
  # alongside keys and gamepad controls.
  class TouchGestures
    record Tap, id : UInt64, x : Float32, y : Float32

    private class Contact
      property x : Float32
      property y : Float32
      property far = false

      def initialize(@start_x : Float32, @start_y : Float32, @started : Float64)
        @x, @y = @start_x, @start_y
      end

      getter start_x : Float32, start_y : Float32, started : Float64
    end

    getter threshold : Float32, length : Float32, tap_slop : Float32, tap_seconds : Float64
    getter min_hold : Float64, bias : Float32
    getter swipe_axis : Control
    getter swipe_left : Control
    getter swipe_right : Control
    getter tap_control : Control
    getter swipe = 0_f32
    getter? swiping = false
    getter? swipe_began = false
    getter? swipe_ended = false
    getter taps = [] of Tap

    @contacts = {} of UInt64 => Contact
    @owner : UInt64?
    @value = 0_f32
    @started = 0.0
    @release_at : Float64?
    @reported = false
    @pending = [] of Tap

    def initialize(*, @threshold = 16_f32, @length = 120_f32, @tap_slop = 14_f32, @tap_seconds = 0.35,
                   @min_hold = 0.08, @bias = 1.2_f32, device : Int32 = 0)
      unless threshold.finite? && threshold > 0 && length.finite? && length >= threshold && tap_slop.finite? && tap_slop >= 0 &&
             tap_seconds.finite? && tap_seconds >= 0 && min_hold.finite? && min_hold >= 0 && bias.finite? && bias >= 1
        raise ArgumentError.new("Expected positive finite gesture distances with length >= threshold, nonnegative times and bias >= 1")
      end
      @swipe_axis = Control.new(:axis, 0, device)
      @swipe_left = Control.new(:button, 0, device)
      @swipe_right = Control.new(:button, 1, device)
      @tap_control = Control.new(:button, 2, device)
    end

    # The touch that currently owns the swipe, if any.
    def owner : UInt64?
      @owner
    end

    def touching? : Bool
      !@contacts.empty?
    end

    def touch(id : UInt64, phase : TouchPhase, x : Float32, y : Float32, time : Float64) : Nil
      raise ArgumentError.new("Touch positions and time must be finite") unless x.finite? && y.finite? && time.finite?
      case phase
      in .begin?
        @contacts[id] = Contact.new(x, y, time)
      in .move?
        contact = @contacts[id]? || return
        move(id, contact, x, y, time)
      in .end?
        contact = @contacts.delete(id) || return
        move(id, contact, x, y, time)
        if @owner == id
          @owner = nil
          @release_at = {time, @started + @min_hold}.max
        elsif !contact.far && time - contact.started <= @tap_seconds
          @pending << Tap.new(id, x, y)
        end
      in .cancel?
        @contacts.delete(id) || return
        if @owner == id
          @owner = nil
          @release_at = -Float64::INFINITY
        end
      end
    end

    private def move(id : UInt64, contact : Contact, x : Float32, y : Float32, time : Float64) : Nil
      contact.x, contact.y = x, y
      dx, dy = x - contact.start_x, y - contact.start_y
      contact.far = true if dx * dx + dy * dy > @tap_slop * @tap_slop
      if @owner.nil? && @release_at.nil? && dx.abs >= @threshold && dx.abs >= dy.abs * @bias
        @owner = id
        @started = time
        @reported = false
      end
      @value = (dx / @length).clamp(-1_f32, 1_f32) if @owner == id
    end

    # Publishes the gesture state for this frame or tick.
    def sample(time : Float64) : Nil
      was = @swiping
      if @owner
        @swiping = true
      elsif release = @release_at
        if @reported && time >= release
          @swiping = false
          @release_at = nil
        elsif release == -Float64::INFINITY
          @swiping = false
          @release_at = nil
        else
          @swiping = true
        end
      else
        @swiping = false
      end
      @swipe = @swiping ? @value : 0_f32
      @reported = true if @swiping
      @swipe_began = @swiping && !was
      @swipe_ended = was && !@swiping
      @taps = @pending
      @pending = [] of Tap
    end

    # Drops every touch and any held swipe, for focus loss or a screen change.
    def cancel : Nil
      @contacts.clear
      @owner = nil
      @release_at = nil
      @pending.clear
      @value = 0_f32
      @swipe = 0_f32
      @swipe_ended = @swiping
      @swiping = false
      @swipe_began = false
      @taps = [] of Tap
    end

    # Writes the sampled gesture to an action map: the signed swipe depth on
    # `swipe_axis`, the held direction on `swipe_left` / `swipe_right`, and a
    # press and release of `tap_control` per tap. Call after `#sample` and
    # before `Actions#tick`.
    def feed(actions : Actions) : Nil
      actions.analog(@swipe_axis, @swipe)
      actions.button(@swipe_left, @swiping && @swipe < 0)
      actions.button(@swipe_right, @swiping && @swipe > 0)
      @taps.each do
        actions.button(@tap_control, true)
        actions.button(@tap_control, false)
      end
    end
  end
end
