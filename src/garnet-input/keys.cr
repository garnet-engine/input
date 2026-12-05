module Garnet::Input
  # A physical keyboard key, independent of the windowing backend.
  #
  # Values follow the US-layout key positions used by GLFW so recorded tapes
  # and `Control.new(:key, key.value)` bindings stay stable across hosts.
  enum Key
    Unknown      =  -1
    Space        =  32
    Apostrophe   =  39
    Comma        =  44
    Minus        =  45
    Period       =  46
    Slash        =  47
    Num0         =  48
    Num1         =  49
    Num2         =  50
    Num3         =  51
    Num4         =  52
    Num5         =  53
    Num6         =  54
    Num7         =  55
    Num8         =  56
    Num9         =  57
    Semicolon    =  59
    Equal        =  61
    A            =  65
    B            =  66
    C            =  67
    D            =  68
    E            =  69
    F            =  70
    G            =  71
    H            =  72
    I            =  73
    J            =  74
    K            =  75
    L            =  76
    M            =  77
    N            =  78
    O            =  79
    P            =  80
    Q            =  81
    R            =  82
    S            =  83
    T            =  84
    U            =  85
    V            =  86
    W            =  87
    X            =  88
    Y            =  89
    Z            =  90
    LeftBracket  =  91
    Backslash    =  92
    RightBracket =  93
    GraveAccent  =  96
    Escape       = 256
    Enter        = 257
    Tab          = 258
    Backspace    = 259
    Insert       = 260
    Delete       = 261
    Right        = 262
    Left         = 263
    Down         = 264
    Up           = 265
    PageUp       = 266
    PageDown     = 267
    Home         = 268
    End          = 269
    CapsLock     = 280
    ScrollLock   = 281
    NumLock      = 282
    PrintScreen  = 283
    Pause        = 284
    F1           = 290
    F2           = 291
    F3           = 292
    F4           = 293
    F5           = 294
    F6           = 295
    F7           = 296
    F8           = 297
    F9           = 298
    F10          = 299
    F11          = 300
    F12          = 301
    Kp0          = 320
    Kp1          = 321
    Kp2          = 322
    Kp3          = 323
    Kp4          = 324
    Kp5          = 325
    Kp6          = 326
    Kp7          = 327
    Kp8          = 328
    Kp9          = 329
    KpDecimal    = 330
    KpDivide     = 331
    KpMultiply   = 332
    KpSubtract   = 333
    KpAdd        = 334
    KpEnter      = 335
    KpEqual      = 336
    LeftShift    = 340
    LeftControl  = 341
    LeftAlt      = 342
    LeftSuper    = 343
    RightShift   = 344
    RightControl = 345
    RightAlt     = 346
    RightSuper   = 347
    Menu         = 348

    # Returns the `Control` that identifies this key on *device*.
    def control(device : Int32 = ANY_DEVICE) : Control
      Control.new(:key, value, device)
    end
  end

  # A mouse button, independent of the windowing backend.
  enum MouseButton
    Left
    Right
    Middle
    Back
    Forward
    Button6
    Button7
    Button8
  end

  # Keyboard modifier state reported with key and pointer input.
  @[Flags]
  enum Modifiers
    Shift
    Control
    Alt
    Super
    CapsLock
    NumLock
  end

  # Pointer cursor shape requested by UI or gameplay. Hosts that support
  # cursors apply `Devices#cursor` after each frame.
  enum Cursor
    Arrow
    Hand
    Text
    Crosshair
    ResizeHorizontal
    ResizeVertical
    Move
    Forbidden
    # Hides the cursor while it is over the window.
    Hidden
  end

  # Phase of a touch contact.
  enum TouchPhase
    Begin
    Move
    End
    Cancel
  end

  # Device id meaning "any device" in `Control` bindings fed by `Input::Plugin`.
  ANY_DEVICE = -1

  # Device id that `Input::Plugin` reports for the keyboard on the global
  # `Actions`, matching the historical UI GLFW adapter default.
  KEYBOARD_DEVICE = 0

  # Returns the `Control` for keyboard *key* on *device*.
  def self.key(key : Key, device : Int32 = ANY_DEVICE) : Control
    Control.new(:key, key.value, device)
  end

  # Returns the `Control` for mouse *button* on *device*.
  def self.mouse_button(button : MouseButton, device : Int32 = ANY_DEVICE) : Control
    Control.new(:mouse_button, button.value, device)
  end

  # Returns the `Control` for a standard gamepad *button* on *device*.
  def self.button(button : GamepadButton, device : Int32 = ANY_DEVICE) : Control
    Control.new(:button, button.value, device)
  end

  # Returns the `Control` for a standard gamepad *axis* on *device*.
  #
  # Axes fed by `Input::Plugin` follow `ActionGamepad`: 0–3 are move X/Y and
  # look X/Y after the radial dead zone with up positive, 4–5 are trigger
  # levels from zero to one.
  def self.axis(axis : GamepadAxis, device : Int32 = ANY_DEVICE) : Control
    Control.new(:axis, axis.value, device)
  end

  # Analog axes of a standard gamepad as fed to `Actions`.
  enum GamepadAxis
    MoveX
    MoveY
    LookX
    LookY
    LeftTrigger
    RightTrigger
  end
end
