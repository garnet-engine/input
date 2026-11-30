module Garnet::Input
  # Interface orientation of a handheld screen. Values match UIKit's
  # `UIInterfaceOrientation`.
  enum ScreenOrientation
    Unknown            = 0
    Portrait           = 1
    PortraitUpsideDown = 2
    LandscapeLeft      = 3
    LandscapeRight     = 4
  end

  # Turns device gravity into a steering-wheel axis: rolling the device
  # clockwise in the plane of its screen steers right.
  #
  # Gravity is in device coordinates (x toward the right edge and y toward
  # the top edge of the device in portrait, z out of the screen), as
  # CoreMotion and Android report it, in units of g. `#calibrate` stores the
  # current roll as centre. `#value` returns the roll from centre divided by
  # `range` radians, with a rescaled `deadzone`, clamped to -1..1, then raised
  # to the power `curve` (keeping its sign). A curve above 1 makes small tilts
  # gentle for fine control while full lock stays at `range`; 1 is linear.
  # The response is direct: no smoothing is applied. When the screen lies nearly
  # flat its roll is meaningless, so the value fades to 0 as the gravity
  # component in the screen plane falls from `flat` to half of it.
  class Tilt
    getter range : Float32
    getter deadzone : Float32
    getter flat : Float32
    getter curve : Float32
    getter center = 0_f32

    def initialize(@range = 0.45_f32, @deadzone = 0.04_f32, @flat = 0.3_f32, @curve = 1_f32)
      validate
    end

    def curve=(@curve : Float32) : Float32
      validate
      @curve
    end

    def range=(@range : Float32) : Float32
      validate
      @range
    end

    def deadzone=(@deadzone : Float32) : Float32
      validate
      @deadzone
    end

    private def validate : Nil
      unless range.finite? && 0 < range <= ::Math::PI && deadzone.finite? && 0 <= deadzone < 1 && flat.finite? && 0 < flat <= 1 &&
             curve.finite? && 0.2 <= curve <= 5
        raise ArgumentError.new("Expected range in (0, pi], dead zone in 0...1, flat limit in (0, 1] and curve in 0.2..5")
      end
    end

    # Gravity's x and y in screen coordinates: x right and y up as the user
    # sees the interface in *orientation*.
    def self.screen_gravity(x : Float32, y : Float32, orientation : ScreenOrientation) : Tuple(Float32, Float32)
      case orientation
      when .landscape_left?       then {y, -x}
      when .landscape_right?      then {-y, x}
      when .portrait_upside_down? then {-x, -y}
      else                             {x, y}
      end
    end

    # Clockwise roll of the screen in radians; 0 when held upright.
    def self.roll(x : Float32, y : Float32, orientation : ScreenOrientation) : Float32
      sx, sy = screen_gravity(x, y, orientation)
      ::Math.atan2(sx, -sy).to_f32
    end

    def calibrate(x : Float32, y : Float32, orientation : ScreenOrientation) : Nil
      @center = Tilt.roll(x, y, orientation) if planar(x, y) >= @flat * 0.5_f32
    end

    def reset : Nil
      @center = 0_f32
    end

    def value(x : Float32, y : Float32, orientation : ScreenOrientation) : Float32
      angle = (Tilt.roll(x, y, orientation) - @center).to_f64
      angle -= 2 * ::Math::PI if angle > ::Math::PI
      angle += 2 * ::Math::PI if angle < -::Math::PI
      raw = (angle / @range).clamp(-1.0, 1.0).to_f32
      magnitude = {(raw.abs - @deadzone) / (1_f32 - @deadzone), 0_f32}.max
      magnitude = magnitude ** @curve unless @curve == 1_f32
      fade = ((planar(x, y) - @flat * 0.5_f32) / (@flat * 0.5_f32)).clamp(0_f32, 1_f32)
      ((raw < 0 ? -magnitude : magnitude) * fade).to_f32
    end

    # Writes `#value` to an analog *control* of an action map, so tilt can be
    # bound with `Actions#bind_axis` next to keys and sticks.
    def feed(actions : Actions, control : Control, x : Float32, y : Float32, orientation : ScreenOrientation) : Nil
      actions.analog(control, value(x, y, orientation))
    end

    private def planar(x : Float32, y : Float32) : Float32
      ::Math.sqrt(x * x + y * y).to_f32
    end
  end
end
