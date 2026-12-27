# What a game's extras menu is made of: image galleries, music rooms, replays
# and tooltips (00gallery.rpy, 00musicroom.rpy, 00action_other.rpy), the seen
# lists they unlock by, and the title's own sound channels.

module Renpy
  # The images and sounds a player has met, one per line in save/seen_images
  # and save/seen_audio (Ren'Py's persistent._seen_images, _seen_audio); kept
  # out of the store as save/seen is.
  module Seen
    # A game's files are read once for each project.
    def self.bind(dir)
      @dir = dir
      @lists = {}
    end

    def self.list(kind)
      return {} if @dir.nil?
      return @lists[kind] if @lists.key?(kind)
      out = {}
      path = "#{@dir}/save/seen_#{kind}"
      File.open(path, "r") { |f| f.read }.split("\n").each { |l| out[l] = true } if File.exist?(path)
      @lists[kind] = out
    end

    def self.mark(kind, name)
      seen = list(kind)
      return if @dir.nil? || seen[name]
      seen[name] = true
      Dir.mkdir("#{@dir}/save") unless File.directory?("#{@dir}/save")
      File.open("#{@dir}/save/seen_#{kind}", "a") { |f| f.write("#{name}\n") }
    end

    def self.unmark(kind, name)
      return if list(kind).delete(name).nil?
      File.open("#{@dir}/save/seen_#{kind}", "w") { |f| f.write(list(kind).keys.map { |k| "#{k}\n" }.join) }
    end

    def self.image_name(v)
      (v.is_a?(Array) ? v : v.to_s.split).join(" ")
    end

    # A sound's file name without its `<from ...>` part.
    def self.audio_name(v)
      v.to_s.sub(/\A<[^>]*>/, "")
    end
  end

  module StdLib
    EXTRAS = "
class _GalleryAllPrior:
    def check(self, all_prior):
        return all_prior

class _GalleryCondition:
    def __init__(self, condition):
        self.condition = condition
    def check(self, all_prior):
        return renpy.python.py_eval(self.condition)

class _GalleryUnlock:
    def __init__(self, images):
        self.images = images
    def check(self, all_prior):
        return all([renpy.seen_image(i) for i in self.images])

class _GalleryImage:
    def __init__(self, gallery, displayables, movie=False, **properties):
        self.gallery = gallery
        self.conditions = []
        self.displayables = displayables
        self.transforms = [None] * len(displayables)
        self.show_properties = {k[5:]: v for k, v in properties.items() if k.startswith('show_')}
    def check_unlock(self, all_prior):
        return all([i.check(all_prior) for i in self.conditions])
    def shown(self):
        return [d if t is None else t(d) for d, t in zip(self.displayables, self.transforms)]

class _GalleryButton:
    def __init__(self, gallery, index):
        self.gallery = gallery
        self.images = []
        self.conditions = []
        self.index = index
    def check_unlock(self):
        for i in self.conditions:
            if not i.check(True):
                return False
        return any([i.check_unlock(False) for i in self.images])

class _GalleryToggleSlideshow(Action, FieldEquality):
    identity_fields = ['gallery']
    def __init__(self, gallery):
        self.gallery = gallery
    def __call__(self):
        self.gallery.slideshow = not self.gallery.slideshow
        renpy.restart_interaction()
    def get_selected(self):
        return self.gallery.slideshow

class _GalleryAction(Action, FieldEquality):
    identity_fields = ['gallery']
    equality_fields = ['index']
    def __init__(self, gallery, index):
        self.gallery = gallery
        self.index = index
    def __call__(self):
        self.gallery.show(self.index)

def Button(child=None, action=None, foreground=None, **properties):
    return renpy._button(child, action, foreground, properties)

def GetTooltip(screen=None, last=False):
    return renpy._tooltip(screen, last)

class _Answer(Action, DictEquality):
    def __init__(self, value):
        self.value = value
    def __call__(self):
        return self.value

class Gallery:
    transition = None
    hover_border = None
    idle_border = None
    locked_button = None
    image_screen = '_gallery'
    def __init__(self):
        self.buttons = {}
        self.button_list = []
        self.button_ = None
        self.image_ = None
        self.unlockable = None
        self.unlocked_advance = False
        self.navigation = False
        self.span_buttons = False
        self.slideshow_delay = 5
        self.slideshow = False
        self.image_screen = '_gallery'
    def button(self, name):
        self.button_ = self.unlockable = _GalleryButton(self, len(self.button_list))
        self.buttons[name] = self.button_
        self.button_list.append(self.button_)
    def image(self, *displayables, **properties):
        self.image_ = self.unlockable = _GalleryImage(self, displayables, **properties)
        self.button_.images.append(self.image_)
    def display(self, *displayables, **properties):
        self.image(*displayables, **properties)
    def transform(self, *transforms):
        self.image_.transforms = transforms
    def unlock(self, *images):
        self.unlockable.conditions.append(_GalleryUnlock(images))
    def condition(self, expression):
        self.unlockable.conditions.append(_GalleryCondition(expression))
    def allprior(self):
        self.unlockable.conditions.append(_GalleryAllPrior())
    def unlock_image(self, *images, **properties):
        self.image(*images, **properties)
        self.unlock(*images)
    def Action(self, name):
        if name not in self.buttons:
            raise Exception(repr(name) + ' is not a button defined in this gallery.')
        b = self.buttons[name]
        return _GalleryAction(self, b.index) if b.check_unlock() else None
    def make_button(self, name, unlocked, locked=None, hover_border=None, idle_border=None, style=None, **properties):
        action = self.Action(name)
        if action is None:
            unlocked = self.locked_button if locked is None else locked
        if hover_border is None:
            hover_border = self.hover_border
        if idle_border is None:
            idle_border = self.idle_border
        return Button(unlocked, action=action, hover_foreground=hover_border, idle_foreground=idle_border, **properties)
    def get_fraction(self, name, format='{seen}/{total}'):
        images = self.buttons[name].images if name is not None else [i for b in self.button_list for i in b.images]
        seen = 0
        all_prior = True
        for i in images:
            if i.check_unlock(all_prior):
                seen += 1
            else:
                all_prior = False
        return format.format(seen=seen, total=len(images), locked=len(images) - seen)
    def show(self, button=0, image=0):
        self.all_images = []
        self.unlocked_images = []
        for bi, b in enumerate(self.button_list):
            all_unlocked = True
            for ii, i in enumerate(b.images):
                self.all_images.append((bi, ii))
                if i.check_unlock(all_unlocked):
                    self.unlocked_images.append((bi, ii))
                else:
                    all_unlocked = False
                    if self.unlocked_advance and button == bi and image == ii:
                        image += 1
        self.slideshow = False
        self.at = (button, image)
        renpy._show_gallery(self)
    def _frame(self):
        button, image = self.at
        if button >= len(self.button_list) or image >= len(self.button_list[button].images):
            return None
        images = self.button_list[button].images
        rv = dict(images[image].show_properties)
        rv.update(locked=self.at not in self.unlocked_images, displayables=images[image].shown(), index=image + 1, count=len(images), gallery=self)
        return rv
    def _go(self, result):
        if result == 'return':
            return False
        images = self.unlocked_images if self.unlocked_advance else self.all_images
        index = images.index(self.at) if self.at in images else -1
        index += -1 if str(result).startswith('previous') else 1
        if index < 0 or index >= len(images):
            return False
        if images[index][0] != self.at[0] and not self.span_buttons:
            return False
        self.at = images[index]
        return True
    def _transition(self, kind):
        return getattr(self, kind + '_transition', self.transition)
    def Return(self):
        return _Answer('return')
    def Next(self, unlocked=False):
        return _Answer('next')
    def Previous(self, unlocked=False):
        return _Answer('previous')
    def ToggleSlideshow(self):
        return _GalleryToggleSlideshow(self)

class _MusicRoomAction(Action, FieldEquality):
    identity_fields = ['mr']
    equality_fields = ['filename', 'kind']
    def __init__(self, mr, kind, filename=None):
        self.mr = mr
        self.kind = kind
        self.filename = filename
        self.selected = self.get_selected()
    def __call__(self):
        renpy.restart_interaction()
        mr = self.mr
        playing = renpy.music.get_playing(mr.channel)
        paused = renpy.music.get_pause(mr.channel)
        if self.kind == 'play':
            if playing == self.filename and paused:
                renpy.music.set_pause(False, mr.channel)
            else:
                mr.play(self.filename, 0)
        elif self.kind == 'random':
            playlist = mr.unlocked_playlist()
            if playlist:
                mr.shuffled = None
                mr.play(renpy.random.choice(playlist), 0)
        elif self.kind == 'pause':
            if playing:
                renpy.music.set_pause(not paused, mr.channel)
        elif self.kind == 'stop' or playing:
            mr.stop()
        else:
            mr.shuffled = None
            mr.play()
    def get_sensitive(self):
        if self.kind == 'play':
            return self.mr.is_unlocked(self.filename)
        return self.kind != 'pause' or renpy.music.get_playing(self.mr.channel) is not None
    def get_selected(self):
        playing = renpy.music.get_playing(self.mr.channel)
        if self.kind == 'play':
            return playing == self.filename
        if self.kind == 'pause':
            return renpy.music.get_pause(self.mr.channel)
        if self.kind == 'random':
            return False
        return (playing is None) == (self.kind == 'stop')
    def periodic(self, st):
        if self.selected != self.get_selected():
            self.selected = self.get_selected()
            renpy.restart_interaction()
        self.mr.periodic(st)
        return .1

class MusicRoom:
    def __init__(self, channel='music', fadeout=0.0, fadein=0.0, loop=True, single_track=False, shuffle=False, stop_action=None):
        self.channel = channel
        self.fadeout = fadeout
        self.fadein = fadein
        self.action = {'': stop_action}
        self.last_playing = None
        self.playlist = []
        self.shuffled = None
        self.filenames = set()
        self.always_unlocked = set()
        self.loop = loop
        self.single_track = single_track
        self.shuffle = shuffle and not single_track
        self.st = -1
    def periodic(self, st):
        if st == self.st:
            return
        if st < self.st:
            self.last_playing = None
        self.st = st
        playing = renpy.music.get_playing(self.channel) or ''
        if self.last_playing != playing:
            renpy.run(self.action.get(playing, None))
            self.last_playing = playing
    def add(self, filename, always_unlocked=False, action=None):
        self.playlist.append(filename)
        self.filenames.add(filename)
        if action:
            self.action[filename] = action
        if always_unlocked:
            self.always_unlocked.add(filename)
    def is_unlocked(self, filename):
        return filename in self.always_unlocked or renpy.seen_audio(filename)
    def unlocked_playlist(self, filename=None):
        if self.shuffle:
            if self.shuffled is None or (filename and self.shuffled[0] != filename):
                self.shuffled = list(self.playlist)
                renpy.random.shuffle(self.shuffled)
                if filename in self.shuffled:
                    self.shuffled.remove(filename)
                    self.shuffled.insert(0, filename)
            playlist = self.shuffled
        else:
            self.shuffled = None
            playlist = self.playlist
        return [i for i in playlist if self.is_unlocked(i)]
    def play(self, filename=None, offset=0, queue=False):
        playlist = self.unlocked_playlist(filename)
        if not playlist:
            return
        if filename is None:
            filename = renpy.music.get_playing(channel=self.channel)
        idx = playlist.index(filename) if filename in playlist else 0
        idx = (idx + offset) % len(playlist)
        if self.single_track:
            playlist = [playlist[idx]]
        elif self.loop:
            playlist = playlist[idx:] + playlist[:idx]
        else:
            playlist = playlist[idx:]
        if queue:
            renpy.music.queue(playlist, channel=self.channel, loop=self.loop)
        else:
            renpy.music.play(playlist, channel=self.channel, fadeout=self.fadeout, fadein=self.fadein, loop=self.loop)
    def queue_if_playing(self):
        filename = renpy.music.get_playing(channel=self.channel)
        if filename is None:
            return
        self.play(None, offset=0 if self.single_track or filename not in self.filenames else 1, queue=True)
    def stop(self):
        renpy.music.stop(channel=self.channel, fadeout=self.fadeout)
    def next(self):
        return self.play(None, 0 if renpy.music.get_playing(channel=self.channel) is None else 1)
    def previous(self):
        return self.play(None, -1)
    def Play(self, filename=None):
        if filename is None:
            return Function(self.play)
        if filename not in self.filenames:
            raise Exception(repr(filename) + ' is not a filename registered with this music room.')
        return _MusicRoomAction(self, 'play', filename)
    def RandomPlay(self):
        return _MusicRoomAction(self, 'random')
    def TogglePlay(self):
        return _MusicRoomAction(self, 'toggle')
    def TogglePause(self):
        return _MusicRoomAction(self, 'pause')
    def Stop(self):
        return _MusicRoomAction(self, 'stop')
    def Next(self):
        return Function(self.next)
    def Previous(self):
        return Function(self.previous)
    def _set(self, name, value, other=None):
        rv = [SelectedIf(getattr(self, name) == value), SetField(self, name, value)]
        if other and value:
            rv.append(SetField(self, other, False))
        return rv + [Function(self.queue_if_playing)]
    def _toggle(self, name, other=None):
        rv = [SelectedIf(getattr(self, name)), ToggleField(self, name)]
        if other:
            rv.append(SetField(self, other, False))
        return rv + [Function(self.queue_if_playing)]
    def SetLoop(self, value):
        return self._set('loop', value)
    def SetSingleTrack(self, value):
        return self._set('single_track', value, 'shuffle')
    def SetShuffle(self, value):
        return self._set('shuffle', value, 'single_track')
    def ToggleLoop(self):
        return self._toggle('loop')
    def ToggleSingleTrack(self):
        return self._toggle('single_track', 'shuffle')
    def ToggleShuffle(self):
        return self._toggle('shuffle', 'single_track')

class Replay(Action, DictEquality):
    def __init__(self, label, scope={}, locked=None):
        self.label = label
        self.scope = scope
        self.locked = locked
    def __call__(self):
        if self.get_sensitive():
            renpy.call_replay(self.label, self.scope)
    def get_sensitive(self):
        if not main_menu:
            return False
        return renpy.seen_label(self.label) if self.locked is None else not self.locked

class EndReplay(Action, DictEquality):
    def __init__(self, confirm=True):
        self.confirm = confirm
    def __call__(self):
        if not self.get_sensitive():
            return
        if self.confirm:
            renpy._ask(renpy._layout('END_REPLAY'), EndReplay(False), None)
        else:
            renpy.end_replay()
    def get_sensitive(self):
        return bool(_in_replay)

class _TooltipAction(Action, FieldEquality):
    identity_fields = ['tooltip']
    equality_fields = ['value']
    def __init__(self, tooltip, value):
        self.tooltip = tooltip
        self.value = value
    def __call__(self):
        if self.tooltip.value != self.value:
            self.tooltip.value = self.value
            renpy.restart_interaction()
    def unhovered(self):
        if self.tooltip.value != self.tooltip.default:
            self.tooltip.value = self.tooltip.default
            renpy.restart_interaction()

class Tooltip:
    def __init__(self, default):
        self.value = default
        self.default = default
    def Action(self, value):
        return _TooltipAction(self, value)
    def action(self, value):
        return _TooltipAction(self, value)
"

    GALLERY_SCREENS = "screen _gallery(locked, displayables, index, count, gallery, **properties):
    if locked:
        add \"#000\"
        text _(\"Image [index] of [count] locked.\") align (0.5, 0.5)
    else:
        for d in displayables:
            add d
    if gallery.slideshow:
        timer gallery.slideshow_delay action Return(\"next\") repeat True
    if gallery.navigation:
        use gallery_navigation(gallery=gallery)

screen gallery_navigation(gallery):
    hbox:
        spacing 20
        align (.98, .98)
        textbutton _(\"prev\") action gallery.Previous()
        textbutton _(\"next\") action gallery.Next()
        textbutton _(\"slideshow\") action gallery.ToggleSlideshow()
        textbutton _(\"return\") action gallery.Return()
"
  end
end

class RenpyVN
  # The images of one gallery button over the menu they were picked in.
  class GalleryShow
    Z = 260

    def initialize(project, store, gallery)
      @project = project
      @store = store
      @gallery = gallery
      @view = nil
      @blend = PlayScene::Blend.new(project, store)
      turn("enter") { open }
    end

    # :close once the last image is left.
    def update
      return @blend.update || !@view.nil? ? nil : :close if @blend.running?
      it = @view.update
      return go("return") if it.nil? && RGSS::Input.trigger?(RGSS::Input::B)
      return RGSS::Input.trigger?(RGSS::Input::C) || Pointer.click? ? go("next") : nil if it.nil? || it.action.nil?
      result = nil
      Renpy.screen_actions(it.action).each do |name, args|
        if name == "Return"
          result = args.nil? || args.empty? ? "next" : Renpy::Expr.value(args[0], it.scope)
        else
          r = Renpy::PyLib.run_action(name, args, it.scope)
          result = r[1] if !r.nil? && r[0] == :return
        end
      end
      return go(result) unless result.nil?
      @view.refresh(@store)
      nil
    end

    def dispose
      @view.dispose unless @view.nil?
      @view = nil
    end

    private

    def go(result)
      ok, on = ask("_go", [result])
      return turn("intra") { open } if ok && on
      turn("exit") { dispose }
      @blend.running? ? nil : :close
    end

    # The block's change under one of the gallery's transitions.
    def turn(kind)
      ok, trans = ask("_transition", [kind])
      return yield if !ok || trans.nil?
      old = RGSS::Graphics.snap_to_bitmap
      r = yield
      @blend.start(old, trans)
      r
    end

    # The view of the image the gallery is at; :close when there is none.
    def open
      dispose
      ok, values = ask("_frame", [])
      sc = @project.screens[Renpy::Python.getattr(@gallery, "image_screen").to_s]
      return :close if !ok || values.nil? || sc.nil?
      @view = ScreenView.new(@project, sc, @store, true, [[], values], lambda { |src| Renpy.screen_actions(src).all? { |n, _| n == "Return" } })
      @view.z = Z
      @view.refresh(@store)
      $stderr.puts "[RENPY-GALLERY] image #{values['index']} of #{values['count']}#{values['locked'] ? ' (locked)' : ''}"
      nil
    end

    def ask(meth, args)
      Renpy::PyLib.screen_call(Renpy::Python.getattr(@gallery, meth), args, @store, "Gallery.#{meth}")
    end
  end

  class PlayScene
    # A transition over a menu: no script waits for it, and nothing of the
    # game's own moves.
    class Blend < PlayScene
      def initialize(project, store)
        @project = project
        @store = store
        @shown = {}
        @atl = {}
        @trans = nil
      end

      def running?
        !@trans.nil?
      end

      # Whether it goes on.
      def update
        update_transition
        running?
      end

      def start(old, trans)
        spec = trans.is_a?(Renpy::PyRef) ? transition_for(trans.src) : nil
        spec ||= Renpy::PyLib.transition_value(trans, "transition", @project.defines, @store)
        @trans_old = old
        run_transition("transition", spec)
      end

      private

      def done?
        false
      end

      def advance; end
    end

    # Sounds outside of a game (the title's menus): the channels alone.
    class Sounds < PlayScene
      def initialize(project, store)
        @project = project
        @store = store
        init_channels
        bind_painter
        Renpy::PyLib.sounds = self
      end

      def update
        tick_audio
      end

      private

      # A native action called from Python in a menu of the title's.
      def run_screen_action(name, args, scope, _view)
        case name
        when "Return" then raise Renpy::ScreenLeave.new(:return, args.empty? ? true : Renpy::Expr.value(args[0], scope))
        when "NullAction" then nil
        when *Renpy::Action::DATA then Renpy::Action.run(name, args, scope, @store, {})
        else raise Renpy::UnsupportedCall, "#{name}() needs a running game here"
        end
        nil
      end

      def action_checked?(src)
        ScreenMenuScene.checked?(@store, src)
      end

      public

      # The music goes on into the game, which stops or replaces it.
      def leave
        @channels.each_value { |c| c.halt }
      end
    end

    private

    # The label a Replay runs, and its scope's variables.
    def init_replay(replay)
      @replay = replay
      Renpy::PyLib.in_replay = replay.nil? ? nil : replay[0]
      return if replay.nil?
      [@store["config.replay_scope"], replay[1]].each do |scope|
        next unless scope.is_a?(Hash)
        scope.each do |k, v|
          @store[k] = v
          @constants.delete(k)
        end
      end
      $stderr.puts "[RENPY-REPLAY] #{replay[0]}"
    end

    def open_gallery(gallery)
      @gallery = GalleryShow.new(@project, @store, gallery)
    end

    def update_gallery
      return if @gallery.update.nil?
      @gallery = nil
    end
  end
end
