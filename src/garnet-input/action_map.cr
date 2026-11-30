require "json"

module Garnet::Input
  # The two axis names of a vector action. (A record rather than a tuple, so
  # no `Tuple(Symbol, Symbol)` joins programs' `Indexable(Symbol)` dispatch.)
  record VectorAxes, x : Symbol, y : Symbol

  class Actions
    @vectors = {} of Symbol => VectorAxes

    # Names a pair of axes so `#vector` can read them together.
    def bind_vector(name : Symbol, x : Symbol, y : Symbol) : Nil
      @vectors[name] = VectorAxes.new(x, y)
    end

    # Returns the named axis pair, with its length capped at one (see `#axes`).
    # Returns `{0, 0}` for an unknown vector.
    def vector(name : Symbol) : Tuple(Float32, Float32)
      if pair = @vectors[name]?
        axes(pair.x, pair.y)
      else
        {0_f32, 0_f32}
      end
    end

    # Returns the named axis pair as a vector, with its length capped at one.
    # The `Garnet::Math::Vec2` form of `#vector`; zero for an unknown vector.
    #
    # ```
    # velocity = actions.vec2(:move) * speed
    # ```
    def vec2(name : Symbol) : Garnet::Math::Vec2
      x, y = vector(name)
      Garnet::Math::Vec2.new(x, y)
    end

    # Reports whether *name* is a bound digital action.
    def action?(name : Symbol) : Bool
      @digital.has_key?(name)
    end
  end

  # A named, remappable set of bindings that can configure any number of
  # `Actions` instances and persist the player's choices as JSON.
  #
  # Action names are symbols declared in code. `#load` and `#merge_json`
  # overlay saved controls onto the actions this map already declares and
  # ignore names it does not know, so a game update can add or remove
  # actions without invalidating old settings.
  #
  # Controls whose device is `ANY_DEVICE` match input from any keyboard or
  # pad routed to the `Actions` being fed, which is how `Input::Plugin`
  # feeds both the global map and each local player's map.
  class ActionMap
    # A digital action: any of *controls* holds it.
    record Button, controls : Array(Control), buffer_ticks : Int32 = 0 do
      include JSON::Serializable
    end

    # A scaled analog source for an `Axis`.
    record Source, control : Control, scale : Float32 = 1_f32, deadzone : Float32 = 0_f32 do
      include JSON::Serializable

      # Converts to the `Analog` that `Actions#bind_axis` takes.
      def analog : Analog
        Analog.new(control, scale, deadzone)
      end
    end

    # A one-dimensional axis built from digital and analog controls.
    record Axis, negative : Array(Control) = [] of Control, positive : Array(Control) = [] of Control,
      analog : Array(Source) = [] of Source do
      include JSON::Serializable
    end

    private record Document, version : Int32, buttons : Hash(String, Button), axes : Hash(String, Axis) do
      include JSON::Serializable
    end

    @buttons = {} of Symbol => Button
    @axes = {} of Symbol => Axis
    @vectors = {} of Symbol => VectorAxes
    @defaults : Tuple(Hash(Symbol, Button), Hash(Symbol, Axis))? = nil

    # Increments on every change, so consumers can reapply the map lazily.
    getter revision = 0

    # Creates an empty map.
    def initialize
    end

    # Declares or replaces digital action *name*.
    def button(name : Symbol, controls : Enumerable(Control), buffer_ticks : Int32 = 0) : self
      list = controls.to_a.uniq
      if buffer_ticks < 0 || list.empty? || list.any?(&.kind.axis?)
        raise ArgumentError.new("Expected digital controls and a nonnegative buffer duration")
      end
      @buttons[name] = Button.new(list, buffer_ticks)
      changed
    end

    # Declares or replaces axis *name*.
    def axis(name : Symbol, *, negative : Enumerable(Control) = [] of Control, positive : Enumerable(Control) = [] of Control,
             analog : Enumerable(Source) = [] of Source) : self
      lows, highs = negative.to_a, positive.to_a
      raise ArgumentError.new("Digital axis inputs must be buttons or keys") if lows.any?(&.kind.axis?) || highs.any?(&.kind.axis?)
      sources = analog.to_a
      sources.each(&.analog) # validates
      @axes[name] = Axis.new(lows, highs, sources)
      changed
    end

    # Names a pair of axes for `Actions#vector`.
    def vector(name : Symbol, x : Symbol, y : Symbol) : self
      @vectors[name] = VectorAxes.new(x, y)
      changed
    end

    # Returns the controls bound to digital action *name*.
    def controls(name : Symbol) : Array(Control)
      (@buttons[name]? || raise ArgumentError.new("Unknown action #{name}")).controls.dup
    end

    # Returns the binding of axis *name*.
    def axis_binding(name : Symbol) : Axis
      @axes[name]? || raise ArgumentError.new("Unknown axis #{name}")
    end

    # Lists declared digital action names.
    def buttons : Array(Symbol)
      @buttons.keys
    end

    # Lists declared axis names.
    def axes : Array(Symbol)
      @axes.keys
    end

    # Replaces every control of digital action *name*.
    def rebind(name : Symbol, controls : Enumerable(Control)) : self
      binding = @buttons[name]? || raise ArgumentError.new("Unknown action #{name}")
      button(name, controls, binding.buffer_ticks)
    end

    # Replaces the control in *slot* of digital action *name*, or appends
    # *control* when *slot* is past the end. Removes *control* from the
    # action's other slots so it is not bound twice.
    def rebind(name : Symbol, slot : Int32, control : Control) : self
      binding = @buttons[name]? || raise ArgumentError.new("Unknown action #{name}")
      raise ArgumentError.new("Binding slot must be nonnegative") if slot < 0
      list = binding.controls.dup
      list.delete(control)
      slot < list.size ? (list[slot] = control) : (list << control)
      button(name, list, binding.buffer_ticks)
    end

    # Restores the bindings captured by `#snapshot_defaults` (or construction
    # through `.default`).
    def reset : self
      if defaults = @defaults
        @buttons = defaults[0].dup
        @axes = defaults[1].dup
        changed
      end
      self
    end

    # Remembers the current bindings as the target of `#reset`.
    def snapshot_defaults : self
      @defaults = {@buttons.dup, @axes.dup}
      self
    end

    # Binds every declared action, axis and vector on *actions*.
    def apply(actions : Actions) : Nil
      @buttons.each { |name, binding| actions.bind(name, binding.controls, binding.buffer_ticks) }
      @axes.each do |name, binding|
        actions.bind_axis(name, negative: binding.negative, positive: binding.positive, analog: binding.analog.map(&.analog))
      end
      @vectors.each { |name, pair| actions.bind_vector(name, pair.x, pair.y) }
    end

    # Returns a new `Actions` configured by this map.
    def actions : Actions
      result = Actions.new
      apply(result)
      result
    end

    # Writes every binding as versioned JSON.
    def to_json(json : JSON::Builder) : Nil
      Document.new(1, @buttons.transform_keys(&.to_s), @axes.transform_keys(&.to_s)).to_json(json)
    end

    # Overlays bindings saved by `#to_json` onto the actions this map declares.
    # Unknown names are ignored. Raises `ArgumentError` for an unsupported
    # version or invalid bindings.
    def merge_json(input : String | IO) : self
      document = Document.from_json(input)
      raise ArgumentError.new("Unsupported action map version") unless document.version == 1
      @buttons.keys.each do |name|
        if saved = document.buttons[name.to_s]?
          button(name, saved.controls, saved.buffer_ticks)
        end
      end
      @axes.keys.each do |name|
        if saved = document.axes[name.to_s]?
          axis(name, negative: saved.negative, positive: saved.positive, analog: saved.analog)
        end
      end
      self
    end

    # Overlays the bindings saved at *path*, if it exists. Returns whether a file was read.
    def load(path : Path | String) : Bool
      return false unless File.file?(path)
      File.open(path) { |io| merge_json(io) }
      true
    end

    # Writes the bindings to *path*, creating its directory.
    def save(path : Path | String) : Nil
      Dir.mkdir_p(File.dirname(path.to_s))
      temporary = "#{path}.tmp"
      File.write(temporary, to_json)
      File.rename(temporary, path.to_s)
    end

    # Returns a copy with independent bindings.
    def dup : ActionMap
      copy = ActionMap.new
      @buttons.each { |name, binding| copy.button(name, binding.controls, binding.buffer_ticks) }
      @axes.each { |name, binding| copy.axis(name, negative: binding.negative, positive: binding.positive, analog: binding.analog) }
      @vectors.each { |name, pair| copy.vector(name, pair.x, pair.y) }
      copy.snapshot_defaults
      copy
    end

    private def changed : self
      @revision += 1
      self
    end

    # The default map, bound to keyboard and any standard gamepad:
    #
    # | Action | Keyboard | Gamepad |
    # |---|---|---|
    # | `:move` (`:move_x`, `:move_y`) | WASD, arrow keys | left stick |
    # | `:look` (`:look_x`, `:look_y`) | none | right stick |
    # | `:confirm` | Enter, Space | A |
    # | `:cancel` | Escape, Backspace | B |
    # | `:pause` | Escape, P | Start |
    # | `:menu_up` … `:menu_right` | arrows, WASD | D-pad |
    #
    # Vectors use screen orientation: positive X is right and positive Y is
    # down, matching logical screen coordinates.
    #
    # `:look` has no keys: any letter cluster (IJKL, QE) collides with keys
    # games use for actions, and keyboard players look with the mouse, whose
    # delta is unbounded and depends on cursor capture and sensitivity, so it
    # is not an axis. Read `Devices#mouse.delta` for mouse look and add keys
    # with `map.axis(:look_x, ...)` when a game wants them.
    def self.default : ActionMap
      map = new
      map.axis(:move_x, negative: [Key::A.control, Key::Left.control], positive: [Key::D.control, Key::Right.control],
        analog: [Source.new(Input.axis(:move_x))])
      map.axis(:move_y, negative: [Key::W.control, Key::Up.control], positive: [Key::S.control, Key::Down.control],
        analog: [Source.new(Input.axis(:move_y), -1_f32)])
      map.axis(:look_x, analog: [Source.new(Input.axis(:look_x))])
      map.axis(:look_y, analog: [Source.new(Input.axis(:look_y), -1_f32)])
      map.vector(:move, :move_x, :move_y)
      map.vector(:look, :look_x, :look_y)
      map.button(:confirm, [Key::Enter.control, Key::Space.control, Key::KpEnter.control, Input.button(:a)])
      map.button(:cancel, [Key::Escape.control, Key::Backspace.control, Input.button(:b)])
      map.button(:pause, [Key::Escape.control, Key::P.control, Input.button(:start)])
      map.button(:menu_up, [Key::Up.control, Key::W.control, Input.button(:dpad_up)])
      map.button(:menu_down, [Key::Down.control, Key::S.control, Input.button(:dpad_down)])
      map.button(:menu_left, [Key::Left.control, Key::A.control, Input.button(:dpad_left)])
      map.button(:menu_right, [Key::Right.control, Key::D.control, Input.button(:dpad_right)])
      map.snapshot_defaults
    end
  end
end
