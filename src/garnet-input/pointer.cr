module Garnet::Input
  # The kind of device behind a pointer event.
  enum PointerType : UInt8
    # A mouse or trackpad.
    Mouse
    # A pen tip: a graphics tablet stylus or Apple Pencil.
    Pen
    # A finger on a touch screen.
    Touch
    # The eraser end of a pen (or a pen in eraser mode).
    Eraser
  end

  # What a pointer device reported along with a position: its type, how hard
  # it presses, how it leans and whether it is near the surface.
  #
  # *pressure* runs from 0 (no contact) to 1 (full pressure). Mice and touches
  # without force sensing report 1 while pressed (a mouse's left button, a
  # touch's contact) and 0 otherwise; `Devices` fills that in for mice.
  #
  # *tilt_x* and *tilt_y* are the pen's lean in degrees from -90 to 90, as in
  # the W3C Pointer Events model: *tilt_x* is the angle between the Y-Z plane
  # and the plane holding the pen and the Y axis, positive to the right, and
  # *tilt_y* the angle between the X-Z plane and the plane holding the pen
  # and the X axis, positive toward the user (down the screen). A pen held
  # upright reads 0, 0; mice and touches always do.
  #
  # *in_range* is false when a pen leaves the tablet's proximity: the last
  # event before it does carries `in_range: false`. Mice and touches are
  # always in range.
  record PointerInfo, type : PointerType = PointerType::Mouse, pressure : Float32 = 0_f32,
    tilt_x : Float32 = 0_f32, tilt_y : Float32 = 0_f32, in_range : Bool = true do
    # A mouse; `Devices` sets its pressure from the left button.
    MOUSE = new
    # A touch contact without force sensing.
    TOUCH = new(PointerType::Touch, 1_f32)

    # A pen sample, clamping *pressure* to 0..1 and tilts to -90..90 degrees
    # (non-finite values read 0). *eraser* reports the eraser end.
    def self.pen(pressure : Number = 0, tilt_x : Number = 0, tilt_y : Number = 0, *,
                 eraser : Bool = false, in_range : Bool = true) : self
      new(eraser ? PointerType::Eraser : PointerType::Pen, unit(pressure), angle(tilt_x), angle(tilt_y), in_range)
    end

    # Converts a pen's *altitude* (radians above the surface, π/2 upright) and
    # *azimuth* (radians clockwise from the screen's +X axis, Y pointing
    # down) to `{tilt_x, tilt_y}` in degrees. This is how iOS reports Apple
    # Pencil orientation.
    def self.tilt(altitude : Number, azimuth : Number) : Tuple(Float32, Float32)
      altitude, azimuth = altitude.to_f64, azimuth.to_f64
      return {0_f32, 0_f32} unless altitude.finite? && azimuth.finite?
      altitude = altitude.clamp(0.0, ::Math::PI / 2)
      return {0_f32, 0_f32} if altitude >= ::Math::PI / 2 - 1e-9
      # Flat on the surface, the lean tends to ±90° along each axis.
      tan = {::Math.tan(altitude), 1e-9}.max
      x = ::Math.atan(::Math.cos(azimuth) / tan) * 180 / ::Math::PI
      y = ::Math.atan(::Math.sin(azimuth) / tan) * 180 / ::Math::PI
      {angle(x), angle(y)}
    end

    # Reports whether a pen tip or eraser produced this sample.
    def stylus? : Bool
      type.pen? || type.eraser?
    end

    # Reports whether the device is near the surface. See the type docs.
    def in_range? : Bool
      in_range
    end

    # Reports whether every field is finite and in range.
    def valid? : Bool
      pressure.finite? && 0 <= pressure <= 1 && tilt_x.finite? && tilt_y.finite? &&
        -90 <= tilt_x <= 90 && -90 <= tilt_y <= 90
    end

    # Returns a copy with fields clamped into range (non-finite values read 0).
    def clamped : self
      valid? ? self : copy_with(pressure: PointerInfo.unit(pressure), tilt_x: PointerInfo.angle(tilt_x), tilt_y: PointerInfo.angle(tilt_y))
    end

    protected def self.unit(value : Number) : Float32
      value = value.to_f32
      value.finite? ? value.clamp(0_f32, 1_f32) : 0_f32
    end

    protected def self.angle(value : Number) : Float32
      value = value.to_f32
      value.finite? ? value.clamp(-90_f32, 90_f32) : 0_f32
    end
  end
end
