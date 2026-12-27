# What a screen does with the pointer besides its buttons: drags and what they
# drop on (renpy/display/dragdrop.py), area pickers, mouse areas, `nearrect` with the focus
# rectangles it follows, `dismiss`, focus masks, and `showif`.

module Renpy
  module StdLib
    DRAGS = "
def _drag_run(f, *args):
    if f is None:
        return None
    if isinstance(f, (list, tuple)):
        rv = None
        for i in f:
            r = _drag_run(i, *args)
            if r is not None:
                rv = r
        return rv
    return f(*args)

def _drag_px(v, size):
    return int(v * size) if isinstance(v, float) else int(v)

def _drag_overlap(a, b):
    w = min(a.x + a.w, b.x + b.w) - max(a.x, b.x)
    h = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
    return w * h if w > 0 and h > 0 else 0

class DragGroup:
    def __init__(self, *children, **properties):
        self.children = list(children)
        self.positions = {}
        self.min_overlap = properties.get('min_overlap', 0)
        self.sensitive = True
        self.z_serial = 0
    def raise_children(self, l):
        for i in l:
            self.z_serial += 1
            i.z = self.z_serial
    def lower_children(self, l):
        for i in l:
            self.z_serial += 1
            i.z = -self.z_serial
    def get_children(self):
        return list(self.children)
    def get_child_by_name(self, name):
        for i in self.children:
            if i.drag_name == name:
                return i
        return None
    def _takes(self, c, joined):
        if c in joined or not c.droppable or c.x is None:
            return False
        return c.drop_allowable is None or c.drop_allowable(c, joined)
    def get_best_drop(self, joined):
        best = 0
        rv = None
        for d in joined:
            for c in self.children:
                n = _drag_overlap(d, c) if c.x is not None else 0
                if n > 0 and n >= best and n >= self.min_overlap and self._takes(c, joined):
                    rv = c
                    best = n
        return rv
    def get_drop_at(self, joined, x, y):
        for c in self.children:
            if c.x is not None and x >= c.x and y >= c.y and x < c.x + c.w and y < c.y + c.h and self._takes(c, joined):
                return c
        return None

class Drag:
    def __init__(self, d=None, drag_name=None, **properties):
        self.drag_name = drag_name
        self.draggable = True
        self.droppable = True
        self.drag_raise = True
        self.drag_offscreen = False
        self.mouse_drop = False
        self.drag_handle = (0.0, 0.0, 1.0, 1.0)
        for k in ['activated', 'dragging', 'dragged', 'dropped', 'clicked', 'hovered', 'unhovered', 'alternate', 'snapped', 'drag_joined', 'drop_allowable']:
            setattr(self, k, None)
        for k, v in properties.items():
            setattr(self, k, v)
        self.child = d
        self.drag_group = None
        self.x = self.y = self.w = self.h = None
        self.start_x = self.start_y = 0
        self.grab_x = self.grab_y = None
        self.parent_width = self.parent_height = None
        self.target_x = self.target_y = None
        self.last_drop = None
        self.drag_moved = False
        self.snapping = False
        self.z = 0
    def set_child(self, d):
        self.child = d
        renpy.restart_interaction()
    def top(self):
        if self.drag_group is not None:
            self.drag_group.raise_children([self])
            renpy.restart_interaction()
    def bottom(self):
        if self.drag_group is not None:
            self.drag_group.lower_children([self])
            renpy.restart_interaction()
    def snap(self, x, y, delay=0, warper=None):
        if self.parent_width is not None:
            x = _drag_px(x, self.parent_width)
            y = _drag_px(y, self.parent_height)
        self.target_x = x
        self.target_y = y
        if self.x is None:
            self.x = x
            self.y = y
        else:
            self._snap = (self.x, self.y, 0.0, delay, warper)
            self.snapping = True
        self._keep(x, y)
        renpy.restart_interaction()
    def _keep(self, x, y):
        if self.drag_group is not None and self.drag_name is not None:
            self.drag_group.positions[self.drag_name] = (x, y)
    def _step(self, dt):
        x, y, t, delay, warper = self._snap
        t += dt
        if t >= delay:
            self.x = self.target_x
            self.y = self.target_y
            self.snapping = False
            return self.snapped is not None
        done = t / delay
        if warper is not None:
            done = warper(done)
        self.x = int(x + (self.target_x - x) * done)
        self.y = int(y + (self.target_y - y) * done)
        self._snap = (x, y, t, delay, warper)
        return False
    def _named(self, i):
        return i if isinstance(i, Drag) else self.drag_group.get_child_by_name(i)
    def _joined(self):
        if self.drag_joined is None:
            return [(self, 0, 0)]
        return [(self._named(i), x, y) for i, x, y in self.drag_joined(self)]
    def _drags(self):
        return [i[0] for i in self._joined()]
    def _grab(self, px, py):
        joined = self._joined()
        if not joined:
            return False
        self._cut = self.snapping
        self.snapping = False
        self.grab_x = px - self.x
        self.grab_y = py - self.y
        for i, x, y in joined:
            if i is self:
                self.grab_x += x
                self.grab_y += y
        self.drag_moved = False
        self.start_x = px - self.grab_x
        self.start_y = py - self.grab_y
        return True
    def _bound(self, i, x, y):
        off = self.drag_offscreen
        if callable(off):
            return off(x, y)
        mx = i.parent_width - i.w
        my = i.parent_height - i.h
        if isinstance(off, tuple):
            if len(off) == 4:
                return (min(max(x, off[0]), mx + off[1]), min(max(y, off[2]), my + off[3]))
            return (min(max(x, off[0] - i.w), i.parent_width - off[0]), min(max(y, off[1] - i.h), i.parent_height - off[1]))
        if not off or off == 'vertical':
            x = min(max(x, 0), mx)
        if not off or off == 'horizontal':
            y = min(max(y, 0), my)
        return (x, y)
    def _move(self, px, py):
        joined = self._joined()
        if not self.drag_moved:
            if self.start_x == px - self.grab_x and self.start_y == py - self.grab_y:
                return False
            self.drag_moved = True
            if self.drag_raise and self.drag_group is not None:
                self.drag_group.raise_children(self._drags())
        for i, xo, yo in joined:
            i.x, i.y = self._bound(i, int(px - self.grab_x + xo), int(py - self.grab_y + yo))
            i.target_x = i.x
            i.target_y = i.y
            i._keep(i.x, i.y)
        if self.drag_group is None:
            self.last_drop = None
        elif self.mouse_drop:
            self.last_drop = self.drag_group.get_drop_at(self._drags(), px, py)
        else:
            self.last_drop = self.drag_group.get_best_drop(self._drags())
        return True

class _DragCall:
    def __init__(self, drag, kind):
        self.drag = drag
        self.kind = kind
    def __call__(self):
        d = self.drag
        k = self.kind
        if k == 'release':
            return self.release(d)
        if k == 'dragging':
            return _drag_run(d._drags()[0].dragging, d._drags())
        if k == 'activated':
            _drag_run(d._drags()[0].activated, d._drags())
            return None
        if k == 'snapped' or k == 'interrupted':
            _drag_run(d.snapped, d, d.target_x, d.target_y, k == 'snapped')
            return None
        return renpy.run(d.hovered if k == 'hovered' else d.unhovered)
    def release(self, d):
        drop = d.last_drop
        moved = d.drag_moved
        d.last_drop = None
        d.drag_moved = False
        d.grab_x = d.grab_y = None
        if not moved:
            if not d.clicked:
                return None
            try:
                return d.clicked(d)
            except TypeError:
                return renpy.run(d.clicked)
        drags = d._drags()
        rv = _drag_run(drags[0].dragged, drags, drop)
        if rv is None and drop is not None:
            rv = _drag_run(drop.dropped, drop, drags)
        return rv

class AreaPicker:
    def __init__(self):
        self.rows = self.cols = None
        self.position = self.changed = self.finished = None
        self.persist = False
        self.rect0 = self.rect1 = None
        self.width = self.height = 1
        self.grabbed = False
        self.calls = []
    def round_to_grid(self, x, y):
        xgrid = self.width / self.rows if self.rows is not None else 1
        ygrid = self.height / self.cols if self.cols is not None else 1
        px = xgrid * round(x / xgrid)
        py = ygrid * round(y / ygrid)
        if x < px:
            px -= xgrid
        if y < py:
            py -= ygrid
        return (px, py, 0 if self.rows is None else xgrid, 0 if self.cols is None else ygrid)
    def get_rect(self):
        if self.rect0 is None or self.rect1 is None:
            return None
        a = self.rect0
        b = self.rect1
        x = min(a[0], b[0])
        y = min(a[1], b[1])
        w = max(a[0] + a[2], b[0] + b[2]) - x
        h = max(a[1] + a[3], b[1] + b[3]) - y
        return (int(x), int(y), int(w), int(h))
    def _event(self, press, release, x, y):
        old = self.get_rect()
        held = self.grabbed
        at = self.round_to_grid(x, y)
        if press:
            self.rect0 = self.rect1 = at
            self.grabbed = True
        elif release:
            self.grabbed = False
        elif not held and not self.persist:
            self.rect0 = at
        if held or not self.persist:
            self.rect1 = at
        rect = self.get_rect()
        self.calls = [(self.position, (x, y))]
        if rect != old:
            self.calls.append((self.changed, rect))
        if release and held and rect:
            self.calls.append((self.finished, rect))
            if not self.persist:
                self.rect0 = self.rect1
        self.calls = [i for i in self.calls if i[0] is not None]
        return len(self.calls) > 0
    def _leave(self):
        self.rect0 = self.rect1 = None
        self.grabbed = False

class _PickCall:
    def __init__(self, picker):
        self.calls = picker.calls
    def __call__(self):
        for f, v in self.calls:
            _drag_run(f, v)

class CaptureFocus(Action, DictEquality):
    def __init__(self, name='default'):
        self.name = name
    def __call__(self):
        renpy.capture_focus(self.name)
        renpy.restart_interaction()

class ToggleFocus(Action, DictEquality):
    def __init__(self, name='default'):
        self.name = name
    def __call__(self):
        if renpy.get_focus_rect(self.name) is not None:
            renpy.clear_capture_focus(self.name)
        else:
            renpy.capture_focus(self.name)
        renpy.restart_interaction()

class ClearFocus(Action, DictEquality):
    def __init__(self, name='default'):
        self.name = name
    def __call__(self):
        renpy.clear_capture_focus(self.name)
        renpy.restart_interaction()

def GetFocusRect(name='default'):
    return renpy.get_focus_rect(name)

class Scroll(Action, DictEquality):
    def __init__(self, id, direction, amount='step', delay=0.0):
        self.id = id
        self.direction = direction
        self.amount = amount
        self.delay = delay
    def __call__(self):
        renpy._scroll(self.id, self.direction, self.amount, True)
    def get_sensitive(self):
        return renpy._scroll(self.id, self.direction, self.amount, False)
"
  end

  # What a `drag` statement gives its Drag; a field a callback set stays until
  # the statement's own value changes, as Ren'Py keeps an unchanged Drag.
  DRAG_FIELDS = %w[drag_name draggable droppable drag_raise drag_handle drag_joined drag_offscreen mouse_drop drop_allowable
                   activated dragging dragged dropped clicked hovered unhovered alternate snapped].freeze
  DRAG_PLACES = %w[pos xpos ypos align xalign yalign anchor xanchor yanchor xcenter ycenter offset xoffset yoffset area].freeze

  def self.screen_nth_key(ctx, node)
    seen = ctx[:nth] ||= {}
    k = "#{node.kind}:#{node.line_no}"
    seen[k] = (seen[k] || 0) + 1
    "#{k}:#{seen[k]}"
  end

  # { obj: the Drag, vals: what the statement last gave, place: its last own
  # position, state: idle, hover, selected_hover or selected_idle }
  def self.screen_drag_record(node, scope, ctx)
    nth = screen_nth_key(ctx, node)
    name = node.props.key?("drag_name") ? Expr.value(node.props["drag_name"], scope) : nil
    recs = ctx[:drags] ||= {}
    rec = recs[name.nil? ? nth : "drag #{Expr.repr(name)}"] ||=
      { obj: Python.instantiate(StdLib.value("Drag"), [], [], scope), vals: {}, place: nil, state: "idle" }
    attrs = rec[:obj].attrs
    DRAG_FIELDS.each do |f|
      next unless node.props.key?(f)
      v = Expr.value(node.props[f], scope)
      next if rec[:vals].key?(f) && Expr.eq?(rec[:vals][f], v)
      rec[:vals][f] = v
      attrs[f] = v
    end
    (ctx[:drag_used] ||= []).push(rec)
    group = ctx[:drag_group]
    group = PyLib.drag_group if group.nil? && !name.nil?
    attrs["drag_group"] = group
    rec
  end

  def self.screen_drag_child(node, rec, scope, ctx, aw, ah)
    own = rec[:obj].attrs["child"]
    unless own.nil?
      inner = ScreenScope.new({ "_drag_child" => own }, scope, ctx[:store])
      return screen_measure(ScreenNode.new(:add, "_drag_child", {}, [], node.line_no), inner, ctx, aw, ah)
    end
    st = rec[:state]
    look = ["#{st}_child", st.start_with?("selected") ? "selected_child" : nil, "#{st.sub('selected_', '')}_child", "child"]
    src = look.compact.map { |k| node.props[k] }.compact.first
    return screen_measure(ScreenNode.new(:add, src, {}, [], node.line_no), scope, ctx, aw, ah) unless src.nil?
    n, s = screen_expand(node.children, scope, ctx, [])[0]
    n.nil? ? ScreenBox.new(0, 0, []) : screen_measure(n, s, ctx, aw, ah)
  end

  def self.screen_lay_drag(node, scope, ctx, aw, ah)
    rec = screen_drag_record(node, scope, ctx)
    box = screen_drag_child(node, rec, scope, ctx, aw, ah)
    attrs = rec[:obj].attrs
    { "w" => box.w, "h" => box.h, "parent_width" => aw, "parent_height" => ah }.each { |k, v| attrs[k] = v }
    items = [ScreenItem.new(:drag, 0, 0, box.w, box.h, nil, nil, scope, node.props, nil, nil, { drag: rec }, nil)]
    screen_shift(box, 0, 0, items)
    items[0].extra[:kids] = items.size - 1
    ScreenBox.new(box.w, box.h, items)
  end

  # Where a drag stands: where its own properties put it until it is moved.
  def self.screen_drag_place(node, scope, box, x, y)
    rec = box.items[0].extra[:drag]
    attrs = rec[:obj].attrs
    place = DRAG_PLACES.map { |k| node.props.key?(k) ? Expr.value(node.props[k], scope) : nil }
    group = attrs["drag_group"]
    if attrs["x"].nil? && !group.nil? && group.attrs["positions"].key?(attrs["drag_name"])
      attrs["x"], attrs["y"] = group.attrs["positions"][attrs["drag_name"]]
      rec[:place] = place
    end
    if attrs["x"].nil? || rec[:place] != place
      attrs["x"] = x
      attrs["y"] = y
      rec[:place] = place
    end
    [attrs["x"], attrs["y"]]
  end

  # An `areapicker` fills the room there is and shows its child over the
  # area picked so far.
  def self.screen_lay_areapicker(node, scope, ctx, aw, ah)
    all = ctx[:drags] ||= {}
    pick = all[screen_nth_key(ctx, node)] ||= Python.instantiate(StdLib.value("AreaPicker"), [], [], scope)
    %w[rows cols position changed finished persist].each do |f|
      pick.attrs[f] = Expr.value(node.props[f], scope) if node.props.key?(f)
    end
    pick.attrs["width"] = aw
    pick.attrs["height"] = ah
    items = [ScreenItem.new(:areapicker, 0, 0, aw, ah, nil, nil, scope, node.props, nil, nil, { pick: pick }, nil)]
    rect = Python.call_value(Python.getattr(pick, "get_rect"), [], [], scope)
    n, s = rect.nil? ? nil : screen_expand(node.children, scope, ctx, [])[0]
    unless n.nil?
      x, y, w, h = rect
      b = screen_measure(n, s, ctx, w, h)
      place = screen_placing(n, b)
      screen_shift(b, x + screen_place(place, s, "x", b.w, w), y + screen_place(place, s, "y", b.h, h), items)
    end
    ScreenBox.new(aw, ah, items)
  end

  def self.screen_lay_draggroup(node, scope, ctx, aw, ah)
    w = screen_size(node, scope, "x", aw) || aw
    h = screen_size(node, scope, "y", ah) || ah
    groups = ctx[:drags] ||= {}
    group = groups[screen_nth_key(ctx, node)] ||= Python.instantiate(StdLib.value("DragGroup"), [], [], scope)
    group.attrs["min_overlap"] = Expr.value(node.props["min_overlap"], scope) if node.props.key?("min_overlap")
    outer = ctx[:drag_group]
    ctx[:drag_group] = group
    kids = screen_expand(node.children, scope, ctx, []).map { |n, s| [n, s, screen_measure(n, s, ctx, w, h)] }
    ctx[:drag_group] = outer
    drags = kids.select { |n, _, _| n.kind == :drag }
    group.attrs["children"] = drags.map { |_, _, b| b.items[0].extra[:drag][:obj] }
    level = lambda { |n, b| n.kind == :drag ? b.items[0].extra[:drag][:obj].attrs["z"] : 0 }
    items = []
    kids.each_with_index.sort_by { |k, i| [level.call(k[0], k[2]), i] }.each do |k, _|
      n, s, b = k
      x = screen_place(screen_placing(n, b), s, "x", b.w, w)
      y = screen_place(screen_placing(n, b), s, "y", b.h, h)
      x, y = screen_drag_place(n, s, b, x, y) if n.kind == :drag
      screen_shift(b, x, y, items)
    end
    ScreenBox.new(w, h, items)
  end

  # `nearrect`: its children beside a rectangle of the screen, on the other
  # side when the one asked for has no room.
  def self.screen_lay_nearrect(node, scope, ctx, aw, ah)
    props = node.props
    rect = props.key?("focus") ? PyLib.focus_rects[Expr.value(props["focus"], scope)] : Expr.value(props["rect"], scope)
    return ScreenBox.new(aw, ah, []) if rect.nil?
    px, py, pw, ph = rect
    side = props.key?("preferred_side") ? Expr.value(props["preferred_side"], scope) : nil
    side ||= props.key?("prefer_top") && Expr.truthy?(Expr.value(props["prefer_top"], scope)) ? "top" : "bottom"
    down = side == "top" || side == "bottom"
    rw = down ? aw : [px, aw - px - pw].max
    rh = down ? [py, ah - py - ph].max : ah
    items = []
    screen_expand(node.children, scope, ctx, []).each do |n, s|
      b = screen_measure(n, s, ctx, rw, rh)
      place = screen_placing(n, b)
      fixed = place.reject { |k, _| k == "offset" || k == "xoffset" || k == "yoffset" }
      x = screen_place(fixed, s, "x", b.w, pw)
      y = screen_place(fixed, s, "y", b.h, ph)
      ox = screen_place(place, s, "x", b.w, pw) - x
      oy = screen_place(place, s, "y", b.h, ph) - y
      first = side == "top" || side == "left"
      if down
        first = b.h < py || (first && b.h > ah - py - ph) if first || b.h > ah - py - ph
        x = [[px + x, aw - b.w].min, 0].max
        y = first ? py - b.h : py + ph
      else
        first = b.w < px || (first && b.w > aw - px - pw) if first || b.w > aw - px - pw
        y = [[py + y, ah - b.h].min, 0].max
        x = first ? px - b.w : px + pw
      end
      if first != (side == "top" || side == "left") && props.key?("invert_offsets") && Expr.truthy?(Expr.value(props["invert_offsets"], s))
        ox = -ox
        oy = -oy
      end
      screen_shift(b, x + ox, y + oy, items)
    end
    ScreenBox.new(aw, ah, items)
  end

  # A `showif` branch: like an if's, but the transforms of its children are
  # told "appear", "show" and "hide", and a hidden one plays its hide first.
  # ctx[:showifs] keeps { on:, keys: } of each by its place in the screen.
  def self.screen_showif(node, on, scope, ctx, out)
    key = screen_nth_key(ctx, node)
    all = ctx[:showifs] ||= {}
    st = all[key]
    was = st.nil? ? nil : st[:on]
    st = all[key] = { on: false, keys: [] } if st.nil?
    recs = ctx[:tfs] || {}
    leaving = false
    if !on
      leaving = was == true || was == :leaving
      if was == :leaving && st[:keys].none? { |k| recs.key?(k) && recs[k][:player].hiding? }
        leaving = false
      elsif was == true
        busy = st[:keys].map { |k| recs.key?(k) && recs[k][:player].event("hide") }
        leaving = busy.any?
      end
    end
    st[:on] = on || (leaving ? :leaving : false)
    return unless on || leaving
    pairs = screen_expand(node.children, scope, ctx, [])
    st[:keys] = pairs.flat_map { |n, _| (n.tfs || []).map { |t| t[0] } }
    if on && was != true
      events = ctx[:tf_events] ||= {}
      st[:keys].each { |k| events[k] = was.nil? ? "appear" : "show" }
    end
    pairs = pairs.map { |n, s| [screen_inert(n), s] } if leaving
    out.concat(pairs)
  end

  def self.screen_inert(node)
    kids = node.children.map { |c| screen_inert(c) }
    out = ScreenNode.new(node.kind, node.arg, node.props.reject { |k, _| k == "action" }, kids, node.line_no, node.prefix)
    out.tfs = node.tfs
    out
  end

  module PyLib
    class << self
      # Where the lit button is, [x, y, w, h], and the rectangles captured from
      # it by name; the drag group of the named drags outside any.
      attr_accessor :lit_rect
      attr_writer :drag_group
      attr_reader :views
    end
    @focus_rects = {}
    @views = []

    def self.focus_rects
      @focus_rects
    end

    def self.drag_group
      @drag_group ||= Python.instantiate(StdLib.value("DragGroup"), [], [], nil)
    end

    def self.capture_focus(name)
      @lit_rect.nil? ? @focus_rects.delete(name) : @focus_rects[name] = @lit_rect
      nil
    end

    def self.clear_focus(name)
      name.nil? ? @focus_rects.clear : @focus_rects.delete(name)
      nil
    end

    # The item with an id in the screens open, the last one first.
    def self.item_with_id(id, screen = nil)
      @views.reverse_each do |v|
        next unless screen.nil? || v.name == screen
        it = v.item_with_id(id)
        return [v, it] unless it.nil?
      end
      nil
    end

    # renpy.get_widget: only a Drag is an object here.
    def self.widget(screen, id)
      _, it = item_with_id(id, screen)
      it.nil? || it.kind != :drag ? nil : it.extra[:drag][:obj]
    end

    # Scroll(id, direction, amount): whether it can go on that way, run: goes.
    def self.scroll(id, direction, amount, run)
      v, it = item_with_id(id)
      if it.nil? || it.kind != :viewport
        raise ExprError, "Scroll: no viewport or vpgrid with the id #{Expr.repr(id)}" if run
        return false
      end
      words = direction.to_s.split
      across = words[0] == "horizontal"
      sign = words.last == "decrease" ? -1 : 1
      off, max, size = across ? [it.extra[:xoff], it.extra[:xmax], it.w] : [it.extra[:off], it.extra[:max], it.h]
      return sign > 0 ? off < max : off > 0 unless run
      by = case amount
           when "step" then size / 10
           when "page" then size
           when Float then (amount * max).to_i
           else amount.to_i
           end
      v.scroll_by(it, across ? sign * by : 0, across ? 0 : sign * by)
      nil
    end
  end
end

class RenpyVN
  class ScreenView
    def item_with_id(id)
      (@items || []).find { |it| it.props.key?("id") && Renpy::Expr.value(it.props["id"], it.scope) == id }
    end

    # A press on a drag, a move of the held one or its release: nil when none
    # of it was this frame's, :held, or an item that runs a callback.
    def drag_input
      if @held.nil?
        r = drag_grab
        return r.nil? ? pick_input : r
      end
      it = @items.find { |o| o.kind == :drag && o.extra[:drag].equal?(@held) }
      if it.nil?
        @held = nil
        return nil
      end
      return :held if Pointer.down? && !Pointer.moved?
      done = !Pointer.down?
      if Pointer.moved?
        ok, moved = drag_call(@held, "_move", drag_point(it))
        drag_states
        refresh(@store)
        # The release is told a frame after its last move.
        return drag_item(@held, "dragging") if ok && moved && !@held[:obj].attrs["dragging"].nil?
      end
      return :held unless done
      rec = @held
      @held = nil
      drag_states
      refresh(@store)
      drag_item(rec, "release")
    end

    # What the pointer does to an `areapicker` it is on, as drag_input.
    def pick_input
      return nil unless Pointer.active?
      i = @items.rindex { |o| o.kind == :areapicker }
      return nil if i.nil?
      it = @items[i]
      pick = it.extra[:pick]
      held = pick.attrs["grabbed"]
      if !over?(it) || @items[(i + 1)..].any? { |o| live?(o) && over?(o) }
        return nil if pick.attrs["rect0"].nil? && pick.attrs["rect1"].nil?
        pick_call(pick, "_leave", [])
        refresh(@store)
        return nil
      end
      press = Pointer.click?
      release = held && !Pointer.down?
      return held ? :held : nil unless press || release || Pointer.moved?
      x, y = pointer_at(it)
      ok, tell = pick_call(pick, "_event", [press, release, (x - it.x).to_i, (y - it.y).to_i])
      refresh(@store)
      return held || press ? :held : nil unless ok && tell
      act = Renpy::Python.instantiate(Renpy::StdLib.value("_PickCall"), [pick], [], @store)
      Renpy::ScreenItem.new(:drag_call, 0, 0, 0, 0, "pick", "_drag_act", Renpy::ScreenScope.new({ "_drag_act" => act }, @store, @store), {}, nil)
    end

    def drag_held?
      !@held.nil?
    end

    # `alternate` of what the pointer is on. The right button comes as Cancel.
    def alternate_item
      return nil unless Pointer.active? && RGSS::Input.trigger?(RGSS::Input::B)
      it = @items.reverse.find { |o| o.props.key?("alternate") && over?(o) }
      it.nil? ? nil : Renpy::ScreenItem.new(:alternate, 0, 0, 0, 0, "", it.props["alternate"], it.scope, {}, nil)
    end

    # The click a `dismiss` takes: one on nothing above it.
    def dismiss_item
      it = @items.reverse.find { |o| o.kind == :dismiss }
      return nil if it.nil? || !Pointer.click?
      above = @items[(@items.index(it) + 1)..]
      return nil if above.any? { |o| (live?(o) || (o.kind == :frame && modal_frame?(o))) && over?(o) }
      it
    end

    private

    def modal_frame?(it)
      it.props.key?("modal") && Renpy::Expr.truthy?(Renpy::Expr.value(it.props["modal"], it.scope))
    end

    def pick_call(pick, meth, args)
      Renpy::PyLib.screen_call(Renpy::Python.getattr(pick, meth), args, @store, "areapicker #{meth}")
    end

    def drag_call(rec, meth, args)
      Renpy::PyLib.screen_call(Renpy::Python.getattr(rec[:obj], meth), args, @store, "drag #{meth}")
    end

    # A drag's callback as an item to run, whose value ends the interaction.
    def drag_item(rec, kind)
      act = Renpy::Python.instantiate(Renpy::StdLib.value("_DragCall"), [rec[:obj], kind], [], @store)
      $stderr.puts "[RENPY-DRAG] #{@name}: #{kind} #{Renpy::Expr.repr(rec[:obj].attrs['drag_name'])}" unless kind == "dragging"
      Renpy::ScreenItem.new(:drag_call, 0, 0, 0, 0, kind, "_drag_act", Renpy::ScreenScope.new({ "_drag_act" => act }, @store, @store), {}, nil)
    end

    # The pointer in the drag's own container.
    def drag_point(it)
      x, y = pointer_at(it)
      at = it.extra[:drag][:obj].attrs
      [(x - it.x + at["x"]).to_i, (y - it.y + at["y"]).to_i]
    end

    # The drag under the pointer that a press would take: the topmost one, with
    # no live button of its own or above it there.
    def drag_under
      @items.reverse_each do |it|
        next unless it.kind == :drag ? drag_over?(it) : live?(it) && over?(it)
        return it.kind == :drag ? it : nil
      end
      nil
    end

    def drag_over?(it)
      at = it.extra[:drag][:obj].attrs
      return false if at["x"].nil? || !(Renpy::Expr.truthy?(at["draggable"]) || !at["clicked"].nil?)
      return false unless over?(it)
      x, y = pointer_at(it)
      l, t, w, h = at["drag_handle"].each_with_index.map { |v, i| Renpy.screen_px(v, i.even? ? it.w : it.h) }
      x -= it.x
      y -= it.y
      x >= l && y >= t && x < l + w && y < t + h
    end

    def drag_grab
      return nil unless Pointer.click?
      it = drag_under
      return nil if it.nil?
      rec = it.extra[:drag]
      ok, held = drag_call(rec, "_grab", drag_point(it))
      return nil unless ok && held
      @held = rec
      drag_states
      refresh(@store)
      cut = rec[:obj].attrs["_cut"]
      return drag_item(rec, "interrupted") if cut && !rec[:obj].attrs["snapped"].nil?
      rec[:obj].attrs["activated"].nil? ? :held : drag_item(rec, "activated")
    end

    # Which child each drag shows; true when one changed.
    def drag_states
      states = {}
      unless @held.nil?
        a = @held[:obj].attrs
        if a["drag_moved"]
          _, drags = drag_call(@held, "_drags", [])
          (drags || []).each { |d| states[d.object_id] = "selected_hover" }
          states[a["last_drop"].object_id] = "selected_idle" unless a["last_drop"].nil?
        end
      end
      changed = false
      drag_records.each do |r|
        st = states[r[:obj].object_id] || (r.equal?(@held) || r.equal?(@drag_lit) ? "hover" : "idle")
        changed = true if st != r[:state]
        r[:state] = st
      end
      changed
    end

    def drag_records
      @items.select { |it| it.kind == :drag }.map { |it| it.extra[:drag] }
    end

    # A frame of the snapping drags, and of what the pointer entered or left:
    # a drag or a mouse area. A callback comes back as an item.
    def step_drags
      moved = false
      ended = nil
      drag_records.each do |r|
        next unless r[:obj].attrs["snapping"]
        ok, tell = drag_call(r, "_step", [Renpy::ATL::FRAME])
        r[:obj].attrs["snapping"] = false unless ok
        moved = true
        ended = r if ok && tell
      end
      refresh(@store) if moved
      ended.nil? ? step_hover : drag_item(ended, "snapped")
    end

    def step_hover
      return nil unless Pointer.active? && @held.nil? && @items.any? { |it| it.kind == :drag || it.kind == :mousearea }
      it = drag_under
      rec = it.nil? ? nil : it.extra[:drag]
      unless rec.equal?(@drag_lit)
        was = @drag_lit
        @drag_lit = rec
        Renpy::PyLib.lit_rect = it.nil? ? nil : shown_rect(it)
        tell_tooltip(it) unless [was.nil? ? nil : was[:tip], it.nil? ? nil : it.props["tooltip"]].compact.empty?
        rec[:tip] = it.props["tooltip"] unless rec.nil?
        refresh(@store) if drag_states
        return drag_item(rec, "hovered") unless rec.nil? || rec[:obj].attrs["hovered"].nil?
        return drag_item(was, "unhovered") unless was.nil? || was[:obj].attrs["unhovered"].nil?
      end
      areas = @items.select { |o| o.kind == :mousearea }
      areas.each_with_index do |o, i|
        inside = over?(o)
        next if inside == (@areas[i] || false)
        @areas[i] = inside
        src = o.props[inside ? "hovered" : "unhovered"]
        return Renpy::ScreenItem.new(:hover, 0, 0, 0, 0, "", src, o.scope, {}, nil) unless src.nil?
      end
      nil
    end

    # Whether the pointer is on a clear part of a `focus_mask`: True is the
    # item's own picture.
    def masked_out?(it)
      src = it.props["focus_mask"]
      return false if src.nil? || src == "None"
      v = Renpy::Expr.value(src, it.scope)
      name = v.is_a?(String) ? v : nil
      if v == true
        i = @items.index { |o| o.equal?(it) }
        kids = it.extra.is_a?(Hash) ? it.extra[:kids] || 0 : 0
        own = [it] + (@items[(i || 0) + 1, kids] || [])
        pic = own.find { |o| o.kind == :imagebutton || o.kind == :image }
        name = pic.nil? ? nil : pic.text
      end
      b = name.nil? ? nil : image(name)
      if b.nil?
        note("focus_mask #{src}: not a picture; the whole box takes the pointer")
        return false
      end
      x, y = pointer_at(it)
      x = (x - it.x).to_i
      y = (y - it.y).to_i
      x < 0 || y < 0 || x >= b.width || y >= b.height || b.get_pixel(x, y).alpha < 1
    end
  end
end
