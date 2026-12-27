# Ren'Py's own Python library: the actions and functions of common/*.rpy a
# game uses as values, in Python, and the renpy.* calls the engine answers.

module Renpy
  # What an action's call does to the interaction it runs in: kind :return
  # (value: the result), :jump or :call (args: [label, positional, keyword]).
  # Not an ExprError, so a game's `except` does not stop it, as in Ren'Py.
  class ScreenLeave < StandardError
    attr_reader :kind, :value

    def initialize(kind, value)
      super("the interaction ends (#{kind})")
      @kind = kind
      @value = value
    end
  end

  module StdLib
    # Actions the interpreter runs from their source (run_screen_action); as
    # a Python value each is an object that hands its arguments over there.
    NATIVE = (%w[Return Jump Call Show ShowTransient ToggleScreen Hide NullAction ShowMenu Quit MainMenu Preference Language
                 Rollback Skip QuickSave QuickLoad] + Action::DATA + VOICE_ACTIONS).freeze

    NATIVE_SOURCE = "
class NAME(Action, DictEquality):
    def __init__(self, *args, **kwargs):
        self.args = args
        self.kwargs = kwargs
    def __call__(self):
        return renpy._run_native('NAME', self.args, self.kwargs)
    def get_selected(self):
        return renpy._native_selected('NAME', self.args, self.kwargs)
    def get_sensitive(self):
        return renpy._native_sensitive('NAME', self.args, self.kwargs)
"

    SOURCE = "
class NoRollback:
    pass

class DictEquality:
    def __eq__(self, o):
        return self is o or (type(self) is type(o) and self.__dict__ == o.__dict__)
    def __ne__(self, o):
        return not (self == o)
    def __hash__(self):
        rv = 0
        for v in self.__dict__.values():
            rv ^= hash(v)
        return rv

class FieldEquality:
    equality_fields = []
    identity_fields = []
    def __eq__(self, o):
        if type(self) is not type(o):
            return False
        for k in self.equality_fields:
            if self.__dict__.get(k) != o.__dict__.get(k):
                return False
        for k in self.identity_fields:
            if self.__dict__.get(k) is not o.__dict__.get(k):
                return False
        return True
    def __ne__(self, o):
        return not (self == o)
    def __hash__(self):
        rv = 0
        for k in self.equality_fields:
            rv ^= hash(self.__dict__.get(k))
        return rv

class Play(Action, DictEquality):
    def __init__(self, channel, file, selected=None, **kwargs):
        self.channel = channel
        self.file = file
        self.kwargs = kwargs
        self.can_be_selected = renpy.music.is_music(channel) if selected is None else selected
    def __call__(self):
        renpy.music.play(self.file, channel=self.channel, **self.kwargs)
        renpy.restart_interaction()
    def get_selected(self):
        return self.can_be_selected and renpy.music.get_playing(self.channel) == self.file

class Queue(Action, DictEquality):
    def __init__(self, channel, file, **kwargs):
        self.channel = channel
        self.file = file
        self.kwargs = kwargs
    def __call__(self):
        renpy.music.queue(self.file, channel=self.channel, **self.kwargs)
        renpy.restart_interaction()

class Stop(Action, DictEquality):
    def __init__(self, channel, **kwargs):
        self.channel = channel
        self.kwargs = kwargs
    def __call__(self):
        renpy.music.stop(channel=self.channel, **self.kwargs)
        renpy.restart_interaction()

class PauseAudio(Action, DictEquality):
    def __init__(self, channel, value=True):
        self.channel = channel
        self.value = value
    def __call__(self):
        value = not renpy.music.get_pause(self.channel) if self.value == 'toggle' else self.value
        renpy.music.set_pause(value, channel=self.channel)
        renpy.restart_interaction()
    def get_selected(self):
        return self.value != 'toggle' and renpy.music.get_pause(self.channel) == self.value

class SetMixer(Action, DictEquality):
    def __init__(self, mixer, volume):
        self.mixer = mixer
        self.volume = volume
    def __call__(self):
        renpy._set_volume(self.mixer, self.volume)
        renpy.restart_interaction()
    def get_selected(self):
        return renpy._get_volume(self.mixer) == self.volume

class SetMute(Action, DictEquality):
    def __init__(self, mixer, mute):
        self.mixers = [mixer] if isinstance(mixer, str) else mixer
        self.mute = mute
    def __call__(self):
        for i in self.mixers:
            renpy._set_mute(i, self.mute)
        renpy.restart_interaction()
    def get_selected(self):
        return all(renpy._get_mute(i) == self.mute for i in self.mixers)

class ToggleMute(Action, DictEquality):
    def __init__(self, mixer):
        self.mixers = [mixer] if isinstance(mixer, str) else mixer
    def __call__(self):
        mute = not self.get_selected()
        for i in self.mixers:
            renpy._set_mute(i, mute)
        renpy.restart_interaction()
    def get_selected(self):
        return all(renpy._get_mute(i) for i in self.mixers)

class Function(Action):
    update_screens = True
    def __init__(self, callable, *args, **kwargs):
        self.callable = callable
        self.args = args
        self.update_screens = kwargs.pop('_update_screens', True)
        self.kwargs = kwargs
    def __eq__(self, o):
        return type(self) is type(o) and self.callable == o.callable and self.args == o.args and self.kwargs == o.kwargs
    def __call__(self):
        rv = self.callable(*self.args, **self.kwargs)
        if self.update_screens:
            renpy.restart_interaction()
        return rv

class With(Action, DictEquality):
    def __init__(self, transition):
        self.transition = transition
    def __call__(self):
        renpy.transition(self.transition)
        renpy.restart_interaction()

class Notify(Action, DictEquality):
    def __init__(self, message):
        self.message = message
    def __call__(self):
        renpy.notify(self.message)

class OpenURL(Action, DictEquality):
    def __init__(self, url):
        self.url = url
    def __call__(self):
        renpy.open_url(self.url)

class Confirm(Action, DictEquality):
    def __init__(self, prompt, yes, no=None, confirm_selected=False, **kwargs):
        self.prompt = prompt
        self.yes = yes
        self.no = no
        self.confirm_selected = confirm_selected
        self.kwargs = kwargs
    def __call__(self):
        if self.get_selected() and not self.confirm_selected:
            return renpy.run(self.yes)
        renpy._ask(self.prompt, self.yes, self.no)
    def get_sensitive(self):
        return self.yes is not None and renpy.is_sensitive(self.yes)
    def get_selected(self):
        return renpy.is_selected(self.yes)

class SetFieldAction(Action, FieldEquality):
    def __call__(self):
        self.write(self.value_to_set())
        renpy.restart_interaction()
    def current_value(self):
        if self.kind == 'Dict':
            return self.object[self.name]
        if self.kind == 'Field':
            return getattr(self.object, self.name)
        return renpy._get_name(self.kind, self.name)
    def write(self, value):
        if self.kind == 'Dict':
            self.object[self.name] = value
        elif self.kind == 'Field':
            setattr(self.object, self.name, value)
        else:
            renpy._set_name(self.kind, self.name, value)

class CycleAction(SetFieldAction):
    equality_fields = ['kind', 'name', 'values', 'loop']
    identity_fields = ['object']
    def __init__(self, kind, object, name, values, reverse=False, loop=True):
        self.kind = kind
        self.object = object
        self.name = name
        self.values = list(values)[::-1] if reverse else list(values)
        self.loop = loop
    def value_to_set(self):
        v = self.current_value()
        if v not in self.values:
            return self.values[0]
        return self.values[(self.values.index(v) + 1) % len(self.values)]
    def get_sensitive(self):
        if not self.values:
            return False
        return self.loop or self.current_value() != self.values[-1]

class IncrementAction(SetFieldAction):
    equality_fields = ['kind', 'name', 'amount']
    identity_fields = ['object']
    def __init__(self, kind, object, name, amount=1):
        self.kind = kind
        self.object = object
        self.name = name
        self.amount = amount
    def value_to_set(self):
        return self.current_value() + self.amount

def CycleVariable(name, *args, **kwargs):
    return CycleAction('Variable', None, name, *args, **kwargs)

def CycleScreenVariable(name, *args, **kwargs):
    return CycleAction('ScreenVariable', None, name, *args, **kwargs)

def CycleLocalVariable(name, *args, **kwargs):
    return CycleAction('ScreenVariable', None, name, *args, **kwargs)

def CycleField(object, field, *args, **kwargs):
    return CycleAction('Field', object, field, *args, **kwargs)

def CycleDict(dict, key, *args, **kwargs):
    return CycleAction('Dict', dict, key, *args, **kwargs)

def IncrementVariable(name, *args, **kwargs):
    return IncrementAction('Variable', None, name, *args, **kwargs)

def IncrementScreenVariable(name, *args, **kwargs):
    return IncrementAction('ScreenVariable', None, name, *args, **kwargs)

def IncrementLocalVariable(name, *args, **kwargs):
    return IncrementAction('ScreenVariable', None, name, *args, **kwargs)

def IncrementField(object, field, *args, **kwargs):
    return IncrementAction('Field', object, field, *args, **kwargs)

def IncrementDict(dict, key, *args, **kwargs):
    return IncrementAction('Dict', dict, key, *args, **kwargs)

class ActionList(Action, DictEquality):
    def __init__(self, action):
        self.action = action
    def __call__(self):
        return None if renpy._not_action(self.action) else renpy.run(self.action)
    def get_selected(self):
        return renpy.is_selected(self.action)
    def get_sensitive(self):
        return renpy.is_sensitive(self.action)

class SelectedIf(ActionList):
    def get_selected(self):
        return self.action if renpy._not_action(self.action) else renpy.is_selected(self.action)
    def get_sensitive(self):
        return True if renpy._not_action(self.action) else renpy.is_sensitive(self.action)

class SensitiveIf(ActionList):
    def get_selected(self):
        return False if renpy._not_action(self.action) else renpy.is_selected(self.action)
    def get_sensitive(self):
        return self.action if renpy._not_action(self.action) else renpy.is_sensitive(self.action)

class InvertSelected(ActionList):
    def get_selected(self):
        return not renpy.is_selected(self.action)

def If(expression, true=None, false=None):
    return true if expression else false

class GameFile:
    def __init__(self, data):
        self.data = data
        self.at = 0
    def __enter__(self):
        return self
    def __exit__(self, *args):
        return False
    def read(self, size=-1):
        start = self.at
        self.at = len(self.data) if size is None or size < 0 else min(start + size, len(self.data))
        return self.data[start:self.at]
    def readline(self):
        n = self.data.find('\\n', self.at)
        return self.read(-1 if n < 0 else n + 1 - self.at)
    def readlines(self):
        return self.read().splitlines(True)
    def __iter__(self):
        return iter(self.readlines())
    def close(self):
        pass

class ScreenDisplayable:
    def __init__(self, name, scope):
        self.screen_name = [name]
        self.scope = scope

class GenericValue(BarValue, FieldEquality):
    identity_fields = ['object']
    equality_fields = ['name', 'range', 'max_is_zero', 'style', 'offset', 'step']
    def setup(self, object, name, range=None, max_is_zero=False, style='bar', offset=0, step=None, action=None, force_step=False, min=None, max=None):
        if max is not None and min is not None:
            range = max - min
            offset = min
        self.object = object
        self.name = name
        self.range = range
        self.max_is_zero = max_is_zero
        self.style = style
        self.offset = offset
        self.step = step
        self.action = action
        self.force_step = force_step
    def changed(self, value):
        if self.max_is_zero:
            value = 0 if value == self.range else value + 1
        self.set_value(value + self.offset)
        renpy.restart_interaction()
        return renpy.run(self.action)
    def get_adjustment(self):
        value = self.get_value() - self.offset
        if self.max_is_zero:
            value = self.range if value == 0 else value - 1
        return ui.adjustment(range=self.range, value=value, changed=self.changed, step=self.step)
    def get_style(self):
        return self.style, 'v' + self.style

def _slotname(name, page=None, slot=False):
    if slot:
        return name
    page = renpy._file_page() if page is None else page
    callback = renpy._config('file_slotname_callback')
    size = renpy._config('linear_saves_page_size')
    if size is not None and str(page).isdigit() and str(name).isdigit():
        return str((int(page) - 1) * size + int(name))
    if callback is not None:
        return callback(str(page), str(name))
    return str(page) + '-' + str(name)

def FileCurrentPage():
    return renpy._file_page()

def FileUsedSlots(page=None, highest_first=True):
    names = renpy.list_slots(_slotname('[0-9]+', page))
    return sorted([int(n.partition('-')[2]) for n in names], reverse=highest_first)

def FileLoadable(name, page=None, slot=False):
    return renpy.can_load(_slotname(name, page, slot))

def FileScreenshot(name, empty=None, page=None, slot=False):
    shot = renpy.slot_screenshot(_slotname(name, page, slot))
    if shot is not None:
        return shot
    if empty is not None:
        return empty
    return Null(renpy._config('thumbnail_width'), renpy._config('thumbnail_height'))

def FileTime(name, format='%b %d, %H:%M', empty='', page=None, slot=False):
    mtime = renpy.slot_mtime(_slotname(name, page, slot))
    return empty if mtime is None else renpy._file_time(format, mtime)

def FileJson(name, key=None, empty=None, missing=None, page=None, slot=False):
    json = renpy.slot_json(_slotname(name, page, slot))
    if json is None:
        return empty
    return json if key is None else json.get(key, missing)

def FileSaveName(name, empty='', page=None, slot=False):
    return FileJson(name, '_save_name', empty=empty, missing=empty, page=page, slot=slot)

def FileNewest(name, page=None, slot=False):
    return renpy.newest_slot('[0-9]+') == _slotname(name, page, slot)

def _unused_slot(page):
    n = int(time.time())
    while renpy.can_load(_slotname(n, page)):
        n += 1
    return n

class FileSave(Action, DictEquality):
    def __init__(self, name, confirm=True, newest=True, page=None, cycle=False, slot=False, action=None):
        self.name = _unused_slot(page) if name is None else name
        self.confirm = confirm
        self.page = page
        self.slot = slot
        self.cycle = cycle
        self.action = action
    def __call__(self):
        if not self.get_sensitive():
            return
        fn = _slotname(self.name, self.page, self.slot)
        if self.confirm and renpy.can_load(fn):
            renpy._ask(renpy._layout('OVERWRITE_SAVE'), FileSave(self.name, confirm=False, page=self.page, cycle=self.cycle, slot=self.slot, action=self.action), None)
            return
        if self.cycle:
            renpy._cycle_saves(_slotname('', self.page, self.slot), renpy._config('quicksave_slots'))
        renpy.save(fn, renpy._save_name())
        renpy.restart_interaction()
        return renpy.run(self.action)
    def get_sensitive(self):
        page = renpy._file_page() if self.page is None else self.page
        return renpy._can_save() and (self.slot or page != 'auto')
    def get_selected(self):
        return bool(self.confirm) and FileNewest(self.name, self.page, self.slot)

class FileLoad(Action, DictEquality):
    def __init__(self, name, confirm=True, page=None, newest=True, cycle=False, slot=False):
        self.name = _unused_slot(page) if name is None else name
        self.confirm = confirm
        self.page = page
        self.newest = newest
        self.slot = slot
    def __call__(self):
        if not self.get_sensitive():
            return
        if self.confirm and renpy._can_save():
            if renpy._config('autosave_on_quit') and not _slotname(self.name, self.page, self.slot).startswith('auto-'):
                renpy.force_autosave()
            renpy._ask(renpy._layout('LOADING'), FileLoad(self.name, confirm=False, page=self.page, slot=self.slot), None)
            return
        renpy.load(_slotname(self.name, self.page, self.slot))
    def get_sensitive(self):
        return FileLoadable(self.name, self.page, self.slot)
    def get_selected(self):
        return bool(self.confirm and self.newest) and FileNewest(self.name, self.page, self.slot)

class FileDelete(Action, DictEquality):
    def __init__(self, name, confirm=True, page=None, slot=False):
        self.name = name
        self.confirm = confirm
        self.page = page
        self.slot = slot
    def __call__(self):
        if not self.get_sensitive():
            return
        if self.confirm:
            renpy._ask(renpy._layout('DELETE_SAVE'), FileDelete(self.name, False, self.page, self.slot), None)
            return
        renpy.unlink_save(_slotname(self.name, self.page, self.slot))
        renpy.restart_interaction()
    def get_sensitive(self):
        return FileLoadable(self.name, self.page, self.slot)

def FileAction(name, page=None, **kwargs):
    if renpy._menu_name() == 'load':
        return FileLoad(name, page=page, **kwargs)
    return FileSave(name, page=page, **kwargs)

class FilePage(Action, DictEquality):
    def __init__(self, page):
        self.page = str(page)
    def __call__(self):
        renpy._file_page(self.page)
        renpy.restart_interaction()
    def get_selected(self):
        return self.page == renpy._file_page()

def FilePageName(auto='a', quick='q'):
    page = renpy._file_page()
    return quick if page == 'quick' else auto if page == 'auto' else page

def FileSlotName(slot, slots_per_page, auto='a', quick='q', format='%s%d'):
    page = renpy._file_page()
    if page == 'quick' or page == 'auto':
        return format % (quick if page == 'quick' else auto, slot)
    return format % ('', (int(page) - 1) * slots_per_page + slot)

class FilePageNext(Action, DictEquality):
    def __init__(self, max=None, wrap=False, auto=True, quick=True):
        auto = auto and renpy._config('has_autosave')
        quick = quick and renpy._config('has_quicksave')
        page = renpy._file_page()
        if page == 'auto':
            page = 'quick' if quick else '1'
        elif page == 'quick':
            page = '1'
        elif max is not None and int(page) + 1 > max:
            page = None if not wrap else 'auto' if auto else 'quick' if quick else '1'
        else:
            page = str(int(page) + 1)
        self.page = page
    def __call__(self):
        if self.page is not None:
            renpy._file_page(self.page)
            renpy.restart_interaction()
    def get_sensitive(self):
        return self.page is not None

class FilePagePrevious(Action, DictEquality):
    def __init__(self, max=None, wrap=False, auto=True, quick=True):
        auto = auto and renpy._config('has_autosave')
        quick = quick and renpy._config('has_quicksave')
        last = str(max) if wrap and max is not None else None
        page = renpy._file_page()
        if page == 'auto':
            page = last
        elif page == 'quick':
            page = 'auto' if auto else last
        elif page == '1':
            page = 'quick' if quick else 'auto' if auto else last
        else:
            page = str(int(page) - 1)
        self.page = page
    def __call__(self):
        if self.page is not None:
            renpy._file_page(self.page)
            renpy.restart_interaction()
    def get_sensitive(self):
        return self.page is not None

class _InputToggle(Action, DictEquality):
    def __init__(self, value, on):
        self.value = value
        self.on = on
    def __call__(self):
        self.value.default = not self.value.default if self.on is None else self.on
        renpy.restart_interaction()
    def get_sensitive(self):
        return self.value.editable

class FilePageNameInputValue(InputValue, DictEquality):
    def __init__(self, pattern='Page {}', auto='Automatic saves', quick='Quick saves', page=None, default=False):
        self.pattern = pattern
        self.auto = auto
        self.quick = quick
        self._page = page
        self.default = default
    def get_page(self):
        return renpy._file_page() if self._page is None else str(self._page)
    @property
    def editable(self):
        return self.get_page().isdigit()
    def get_text(self):
        page = self.get_page()
        if page == 'auto':
            return __(self.auto)
        if page == 'quick':
            return __(self.quick)
        name = renpy._file_page_name(page)
        return __(self.pattern).format(page) if name is None or (not self.default and not name.strip()) else name
    def set_text(self, s):
        if self.editable:
            renpy._file_page_name(self.get_page(), None if s == __(self.pattern).format(self.get_page()) else s)
    def enter(self):
        self.default = False
    def Toggle(self):
        return _InputToggle(self, None)
    def Enable(self):
        return _InputToggle(self, True)
    def Disable(self):
        return _InputToggle(self, False)

class FileTakeScreenshot(Action, DictEquality):
    def __call__(self):
        renpy.take_screenshot()

class DictValue(GenericValue):
    def __init__(self, dict, key, *args, **kwargs):
        self.setup(dict, key, *args, **kwargs)
    def get_value(self):
        return self.object[self.name]
    def set_value(self, value):
        self.object[self.name] = value

class FieldValue(GenericValue):
    def __init__(self, object, field, *args, **kwargs):
        self.setup(object, field, *args, **kwargs)
    def get_value(self):
        return getattr(self.object, self.name)
    def set_value(self, value):
        setattr(self.object, self.name, value)

class MixerValue(BarValue, DictEquality):
    def __init__(self, mixer, step=None, force_step=False):
        self.mixer = mixer
        self.step = step
        self.force_step = force_step
    def set_volume(self, volume):
        renpy._set_volume(self.mixer, volume)
        renpy.restart_interaction()
    def get_adjustment(self):
        return ui.adjustment(range=1.0, value=renpy._get_volume(self.mixer), changed=self.set_volume, step=self.step)
    def get_style(self):
        return 'slider', 'vslider'
"

    # The screen renpy.notify shows when the game has none of its own.
    NOTIFY = "transform _notify_transform:
    xalign .02 yalign .015
    on show:
        alpha 0
        linear .25 alpha 1.0
    on hide:
        linear .5 alpha 0.0

screen notify(message):
    zorder 100
    text \"[message!tq]\" at _notify_transform
    timer 3.25 action Hide('notify')
"

    # name => [header, body lines] of each class and function above.
    def self.table
      return @table unless @table.nil?
      @table = {}
      read_source(SOURCE)
      read_source(EXTRAS)
      read_source(DRAGS)
      NATIVE.each { |n| read_source(NATIVE_SOURCE.gsub("NAME", n)) }
      @table
    end

    def self.read_source(src)
      body = nil
      src.split("\n").each do |line|
        text = line.strip
        next if text.empty?
        if line.start_with?("class ") || line.start_with?("def ")
          body = []
          @table[line[/\A\w+ (\w+)/, 1]] = [text, body]
        else
          body.push([(line.size - line.lstrip.size) / 4 - 1, text])
        end
      end
    end

    def self.key?(name)
      table.key?(name)
    end

    # The class or function called name, made once.
    def self.value(name)
      @made = {} if @made.nil?
      return @made[name] if @made.key?(name)
      header, body = table[name]
      Python.run([[0, header]] + body.map { |n, text| [n + 1, text] }, @made)
      @made[name]
    end

    # Calls whose work is done elsewhere here (prediction, caches, rollback
    # marks): answered None.
    IDLE_CALLS = %w[checkpoint fix_rollback suspend_rollback retain_after_load free_memory predict predict_screen start_predict
                    stop_predict start_predict_screen stop_predict_screen cache_pin cache_unpin choice_for_skipping
                    pure const not_const maximum_framerate set_mouse_pos force_full_redraw add_python_directory
                    clear_keymap_cache set_autoreload].map { |n| "renpy.#{n}" }.freeze
    # Calls that need no running game.
    PROJECT_CALLS = %w[file open_file notl_file has_label has_screen has_image get_all_labels list_images loadable exists open_url log substitute run
                       is_selected is_sensitive _not_action can_load load unlink_save copy_save rename_save
                       list_slots list_saved_games newest_slot slot_mtime slot_json slot_screenshot _file_page _file_page_name
                       _file_time seen_image seen_audio mark_image_seen mark_image_unseen mark_audio_seen mark_audio_unseen
                       _show_gallery _button _tooltip capture_focus clear_capture_focus get_focus_rect get_widget _scroll add_layer translation.dialogue.create_dialogue_map call_replay end_replay _config _layout _menu_name _save_name _can_save].map { |n| "renpy.#{n}" }.freeze
    # Calls the running scene answers (PlayScene#engine_call).
    SCENE_CALLS = %w[notify get_screen current_screen get_screen_variable set_screen_variable showing get_attributes
                     get_showing_tags get_skipping is_skipping in_rollback can_rollback block_rollback get_physical_size quit
                     vibrate save force_autosave take_screenshot save_persistent dynamic invoke_in_new_context end_interaction _run_native _native_selected
                     _native_sensitive _ask _get_volume _set_volume _get_mute _set_mute _get_name
                     _set_name].map { |n| "renpy.#{n}" }.freeze
    # Those the title's menus answer as a game would.
    TITLE_CALLS = %w[_run_native _native_selected _native_sensitive _set_volume _set_mute _get_name _set_name].map { |n| "renpy.#{n}" }.freeze
    # Calls that are statements of the running block (PlayScene#python_hook);
    # as values (Function(renpy.jump, "x")) they go through its hook.
    HOOK_CALLS = %w[pause say jump call show hide scene show_screen hide_screen call_screen full_restart transition
                    with_statement change_language movie_cutscene].map { |n| "renpy.#{n}" }.freeze
    CALLS = (IDLE_CALLS + PROJECT_CALLS + SCENE_CALLS + HOOK_CALLS).freeze

    def self.call(name, args, kw, store)
      return nil if IDLE_CALLS.include?(name)
      return Python.hook_value(name, args, kw, store) if HOOK_CALLS.include?(name)
      return project_call(name, args, kw, store) if PROJECT_CALLS.include?(name)
      scene = PyLib.scene
      return scene.engine_call(name[6..], args, kw, store) unless scene.nil?
      return PyLib.title_host.engine_call(name[6..], args, kw, store) if TITLE_CALLS.include?(name) && PyLib.sounds?
      case name
      when "renpy.end_interaction" then raise ScreenLeave.new(:return, args[0])
      when "renpy.invoke_in_new_context" then Python.call_value(args[0], args[1..], kw.to_a, store)
      when "renpy.quit" then exit
      when "renpy._ask" then $stderr.puts("[RENPY-CONFIRM] #{args[0].inspect}: no prompt at the title; not done")
      when "renpy.get_physical_size" then [RGSS::Graphics.width, RGSS::Graphics.height]
      when "renpy._get_volume" then Renpy.pref_volume(store, mixer(args[0]))
      when "renpy._get_mute" then Renpy.pref_muted?(store, mixer(args[0]))
      when "renpy.in_rollback", "renpy.is_skipping", "renpy.can_rollback", "renpy.showing" then false
      when "renpy.get_screen", "renpy.current_screen", "renpy.get_skipping", "renpy.get_attributes" then nil
      else raise UnsupportedCall, "call to #{name}() needs a running game"
      end
    end

    def self.mixer(name)
      name == "sound" ? "sfx" : name.to_s
    end

    def self.project_call(name, args, kw, store)
      project = PyLib.project
      return Saves.call(name[6..], args, kw, project) if Saves::CALLS.include?(name)
      case name
      when "renpy.run"
        run(args[0], store)
      when "renpy.is_selected" then state(args[0], "get_selected", "SelectedIf", store) { |list| list.any? }
      when "renpy.is_sensitive"
        !args[0].nil? && state(args[0], "get_sensitive", "SensitiveIf", store) { |list| list.all? }
      when "renpy._not_action" then !(args[0].is_a?(Array) || Python.callable?(args[0]))
      when "renpy.seen_image" then Seen.list("images").key?(Seen.image_name(args[0]))
      when "renpy.seen_audio" then Seen.list("audio").key?(Seen.audio_name(args[0]))
      when "renpy.mark_image_seen" then Seen.mark("images", Seen.image_name(args[0]))
      when "renpy.mark_image_unseen" then Seen.unmark("images", Seen.image_name(args[0]))
      when "renpy.mark_audio_seen" then Seen.mark("audio", Seen.audio_name(args[0]))
      when "renpy.mark_audio_unseen" then Seen.unmark("audio", Seen.audio_name(args[0]))
      when "renpy._show_gallery" then raise ScreenLeave.new(:gallery, args[0])
      when "renpy._button" then PyLib.disp("Button", { args: args })
      when "renpy._tooltip"
        # Read while a screen is laid out: it is laid out again on a change.
        PyLib.tooltip_read = true
        Expr.truthy?(args[1]) ? PyLib.last_tooltip : PyLib.tooltip
      when "renpy.capture_focus" then PyLib.capture_focus(args[0] || kw["name"] || "default")
      when "renpy.clear_capture_focus" then PyLib.clear_focus(args.empty? ? kw.fetch("name", "default") : args[0])
      when "renpy.get_focus_rect" then PyLib.focus_rects[args[0] || kw["name"] || "default"]
      when "renpy.translation.dialogue.create_dialogue_map" then project.dialogue_map(args[0])
      when "renpy.add_layer" then Renpy.add_layer(store, args[0] || kw["layer"], args[1] || kw["above"], args[2] || kw["below"])
      when "renpy.get_widget" then PyLib.widget(args[0] || kw["screen"], args[1] || kw["id"])
      when "renpy._scroll" then PyLib.scroll(*args)
      when "renpy.call_replay"
        raise UnsupportedCall, "renpy.call_replay() works from the title's menus" unless PyLib.scene.nil?
        raise ScreenLeave.new(:replay, [args[0], args[1] || kw["scope"] || {}])
      when "renpy.end_replay"
        raise ScreenLeave.new(:end_replay, nil) unless PyLib.in_replay.nil?
      when "renpy.substitute" then Renpy.interpolate(args[0].to_s, args[1].is_a?(Hash) ? Scope.new(args[1], store) : store)
      when "renpy.log" then $stderr.puts("[RENPY-LOG] #{args[0]}")
      when "renpy.open_url" then $stderr.puts("[RENPY] open_url #{args[0].inspect}: no browser is opened from here")
      when "renpy.has_label" then !project.nil? && project.labels.key?(args[0])
      when "renpy.get_all_labels" then project.nil? ? [] : project.labels.keys
      when "renpy.has_screen" then !project.nil? && project.screens.key?(args[0])
      when "renpy.loadable", "renpy.exists"
        return false if project.nil?
        dir = args[1] || kw["directory"]
        file = dir.nil? ? args[0] : "#{dir}/#{args[0]}"
        PyLib.game_files(project).include?(file)
      when "renpy.file", "renpy.open_file", "renpy.notl_file" then game_file(project, args[0].to_s, store)
      when "renpy.list_images" then image_names(project)
      when "renpy.has_image"
        want = args[0].is_a?(Array) ? args[0].join(" ") : args[0].to_s
        exact = args.size > 1 ? args[1] : kw["exact"]
        image_names(project).any? { |n| n == want || (!Expr.truthy?(exact) && n.start_with?("#{want} ")) }
      end
    end

    # open(), of the game's own files and to read them only.
    def self.open_builtin(args, kw, store)
      project = PyLib.project
      dir = project.nil? ? nil : "#{PyLib.game_dir}/"
      mode = args[1] || kw["mode"] || "r"
      unless !dir.nil? && args[0].to_s.start_with?(dir) && %w[r rb rt].include?(mode)
        raise UnsupportedCall, "open(#{Expr.repr(args[0])}, #{Expr.repr(mode)}): only the game's files, to read"
      end
      game_file(project, args[0][dir.size..], store)
    end

    # A GameFile over file name, loose or in an archive.
    def self.game_file(project, name, store)
      data = file_data(project, name)
      raise ExprError, "FileNotFoundError: #{name}: no such game file" if data.nil?
      Python.instantiate(value("GameFile"), [data], [], store)
    end

    def self.file_data(project, name)
      return nil if project.nil? || name.split("/").include?("..")
      path = "#{project.dir}/game/#{name}"
      return File.open(path, "r") { |f| f.read } if File.file?(path)
      a = project.archives.values.find { |x| x.exist?("game/#{name}") }
      a.nil? ? nil : a.read("game/#{name}")
    end

    # The source of the module at path: under game/ or game/python-packages.
    def self.module_source(path)
      project = PyLib.project
      return nil if project.nil?
      ["", "python-packages/"].each do |dir|
        src = file_data(project, "#{dir}#{path}.py") || file_data(project, "#{dir}#{path}/__init__.py")
        return src unless src.nil?
        return "" if PyLib.game_files(project).any? { |f| f.start_with?("#{dir}#{path}/") && f.end_with?(".py") }
      end
      nil
    end

    def self.image_names(project)
      return [] if project.nil?
      return @images[1] if !@images.nil? && @images[0].equal?(project)
      @images = [project, Renpy.image_names(project).sort]
      @images[1]
    end

    # renpy.run: an action or a list of them; the last result that is not
    # None.
    def self.run(action, store)
      return nil if action.nil?
      return Python.call_value(action, [], [], store) unless action.is_a?(Array)
      out = nil
      action.each do |a|
        r = run(a, store)
        out = r unless r.nil?
      end
      out
    end

    # An action's get_selected / get_sensitive; one wrapped in `wrapper`
    # answers for its whole list, else the block folds the answers.
    def self.state(action, meth, wrapper, store, &fold)
      unless action.is_a?(Array)
        return meth == "get_sensitive" unless action.is_a?(PyInstance) && action.cls.find(meth)[0]
        return Expr.truthy?(Python.call_value(Python.getattr(action, meth), [], [], store))
      end
      one = action.find { |a| a.is_a?(PyInstance) && a.cls.name == wrapper }
      return state(one, meth, wrapper, store, &fold) unless one.nil?
      fold.call(action.map { |a| state(a, meth, wrapper, store, &fold) })
    end

    # Adds the screens Ren'Py has of its own to a game without them.
    def self.add_screens(project)
      return if project.screens.key?("notify") && project.screens.key?("_gallery")
      sc = Renpy::Script.parse(NOTIFY, "<notify>")
      project.screens["notify"] = sc.screens["notify"] unless project.screens.key?("notify")
      own = Renpy::Script.parse(GALLERY_SCREENS, "<gallery>").screens
      own.each { |name, s| project.screens[name] = s unless project.screens.key?(name) }
      sc.transforms.each { |name, t| project.transforms[name] = t unless project.transforms.key?(name) }
    end

    # The source of a call of name with these values: a value with no
    # literal of its own is a scratch name in locals.
    def self.call_source(name, args, kw, locals)
      parts = args.map { |v| arg_source(v, locals) }
      kw.each { |k, v| parts.push("#{k}=#{arg_source(v, locals)}") }
      "#{name}(#{parts.join(', ')})"
    end

    def self.arg_source(v, locals)
      return Expr.repr(v) if v.is_a?(String) || v.is_a?(Integer) || v.nil? || v == true || v == false
      return v.name if v.is_a?(PyRef) && v.kind == :transition
      n = "_renpy_arg#{locals.size}"
      locals[n] = v
      n
    end
  end
end

class RenpyVN
  class PlayScene
    # A renpy.* call the running game answers (StdLib::SCENE_CALLS).
    def engine_call(name, args, kw, store)
      case name
      when "notify"
        show_screen("notify", nil, [[], { "message" => Renpy.interpolate(args[0].to_s, @store) }])
        nil
      when "get_screen"
        names = args[0].is_a?(Array) ? args[0] : [args[0]]
        hit = names.find { |n| @screens_shown.key?(n) || (!@screen_call.nil? && @screen_call.name == n) }
        hit.nil? ? nil : screen_object(@screens_shown[hit] || @screen_call)
      when "current_screen" then screen_object(@action_view || @screen_call)
      when "get_screen_variable" then variable_view(args[1] || kw["screen"])&.locals.to_h[args[0]]
      when "set_screen_variable"
        v = variable_view(args[2] || kw["screen"])
        return nil if v.nil?
        v.locals[args[0]] = args[1]
        v.refresh(@store)
        nil
      when "showing"
        want = args[0].is_a?(Array) ? args[0] : args[0].to_s.split
        have = shown_name(asked_key(want[0], args[1] || kw["layer"])).to_s.split
        !want.empty? && have[0, want.size] == want
      when "get_attributes"
        have = shown_name(asked_key(args[0].to_s, args[1] || kw["layer"]))
        have.nil? ? args[2] || kw["if_hidden"] : have.split[1..]
      when "get_showing_tags" then keys_on(args[0] || kw["layer"] || "master").map { |k| key_tag(k) }
      when "get_skipping" then skipping_now? ? "slow" : nil
      when "is_skipping" then skipping_now?
      when "in_rollback" then false
      when "can_rollback" then @rollback.size > 1
      when "block_rollback"
        @rollback.clear
        nil
      when "get_physical_size" then [RGSS::Graphics.width, RGSS::Graphics.height]
      when "quit" then exit
      when "vibrate"
        $stderr.puts "[RENPY] vibrate(#{Renpy::Expr.repr(args[0])}): nothing here vibrates"
      when "save"
        key = Renpy::Saves.key(args[0])
        raise Renpy::ExprError, "renpy.save(#{Renpy::Expr.repr(args[0])}): not a slot name" if key.nil?
        save_shown(key, args[1] || kw["extra_info"])
        nil
      when "force_autosave"
        force_autosave
        nil
      when "take_screenshot"
        take_screenshot
        nil
      when "save_persistent"
        Renpy.save_persistent(@project.dir, @store)
        nil
      when "dynamic"
        args.each { |n| bind_param(n, @store[n]) }
        kw.each { |n, v| bind_param(n, v) }
        nil
      when "invoke_in_new_context" then Renpy::Python.call_value(args[0], args[1..], kw.to_a, store)
      when "end_interaction" then raise Renpy::ScreenLeave.new(:return, args[0])
      when "_run_native" then run_native(args[0], args[1], args[2])
      when "_native_selected", "_native_sensitive" then native_state(name, args[0], args[1], args[2])
      when "_ask" then ask_action(args[0], args[1], args[2], store)
      when "_get_volume" then Renpy.pref_volume(@store, Renpy::StdLib.mixer(args[0]))
      when "_get_mute" then Renpy.pref_muted?(@store, Renpy::StdLib.mixer(args[0]))
      when "_set_volume"
        Renpy.set_pref_volume(@store, @project.dir, Renpy::StdLib.mixer(args[0]), args[1])
        follow_music_volume
        nil
      when "_set_mute"
        Renpy.set_pref_mute(@store, @project.dir, [Renpy::StdLib.mixer(args[0])], Renpy::Expr.truthy?(args[1]))
        follow_music_volume
        nil
      when "_get_name" then Renpy::Action.read(args[0], [Renpy::Expr.repr(args[1])], @store, @store, action_locals)
      when "_set_name"
        Renpy::Action.write(args[0], [Renpy::Expr.repr(args[1])], @store, @store, action_locals, args[2])
        @constants.delete(args[1])
        nil
      end
    end

    private

    def asked_key(tag, layer)
      layer_key(tag, layer.nil? ? "" : "onlayer #{layer}")
    end

    def screen_object(view)
      return nil if view.nil?
      Renpy::Python.instantiate(Renpy::StdLib.value("ScreenDisplayable"), [view.name, view.locals], [], @store)
    end

    # The view a screen variable call means: the named one, else the one
    # whose action runs.
    def variable_view(name)
      return @action_view || @screen_call if name.nil?
      return @screen_call if !@screen_call.nil? && @screen_call.name == name
      @screens_shown[name]
    end

    def action_locals
      v = @action_view || @screen_call
      v.nil? ? {} : v.locals
    end

    def skipping_now?
      @skip_on == true || RGSS::Input.press?(RGSS::Input::CTRL)
    end

    # A NATIVE action called as an object: run from source, and what it does
    # to the interaction raised past the Python that called it.
    def run_native(name, args, kw)
      locals = {}
      src = Renpy::StdLib.call_source(name, args, kw, locals)
      call = Renpy.screen_actions(src)[0]
      ending = run_screen_action(call[0], call[1], Renpy::Scope.new(locals, @store), @action_view)
      raise Renpy::ScreenLeave.new(:ending, ending) unless ending.nil?
      nil
    end

    def native_state(what, name, args, kw)
      locals = {}
      src = Renpy::StdLib.call_source(name, args, kw, locals)
      scope = Renpy::Scope.new(locals, @store)
      return Renpy::Action.sensitive?(src, scope) if what == "_native_sensitive"
      Renpy::Action.selected?(src, scope, @store, action_locals) { |p| action_checked?(p) }
    end

    # Confirm(): the prompt, then the picked action object.
    def ask_action(prompt, yes, no, store)
      view = @action_view
      run = lambda do |act|
        r = act.nil? ? nil : with_action_view(view) { Renpy::PyLib.run_objects(act, store) }
        end_with(action_ending(r)) unless r.nil?
        @prefs.refresh unless @prefs.nil?
      end
      ask_message(Renpy.interpolate(prompt.to_s, @store), lambda { run.call(yes) }, lambda { run.call(no) })
      nil
    end

    def with_action_view(view)
      was = @action_view
      @action_view = view
      yield
    ensure
      @action_view = was
    end

    # What a Python action's result (PyLib.run_objects) does to the
    # interaction: :return, the pc to go on at, or nil.
    def action_ending(r)
      case r[0]
      when :return
        @store["_return"] = r[1]
        @constants.delete("_return")
        :return
      when :ending then r[1]
      when :load
        load_over(r[1])
        nil
      when :gallery
        open_gallery(r[1])
        nil
      when :end_replay
        leave_to_menu("EndReplay()")
        nil
      when :jump, :call then label_ending(r[0], r[1])
      end
    end

    # Jump or Call from an action: the label's pc; a Call returns to the
    # statement after the one on screen.
    def label_ending(kind, leave)
      label, pos, kw = leave
      target = label.is_a?(String) ? @project.labels[label] : nil
      if target.nil?
        $stderr.puts "[RENPY-SCREEN] #{kind}: unknown label #{Renpy::Expr.repr(label)}"
        return nil
      end
      if kind == :call
        $stderr.puts "[RENPY-CALL] action -> #{label}"
        @call_args = pos.empty? && kw.empty? ? nil : [pos, kw]
        @call_stack.push(@choices_win.nil? || @menu_end.nil? ? @pc : @menu_end)
        @call_scopes.push({})
      end
      target
    end

    # An action of a shown screen (or a confirm prompt over one) ended the
    # interaction: a label to go to, or a result, which moves the line on.
    def end_with(ending)
      return if ending.nil?
      return finish_screen_call(ending) unless @screen_call.nil?
      if ending == :return
        if @pausing
          @pausing = false
          @py_result = true
          return advance
        end
        return finish_say if @waiting
        $stderr.puts "[RENPY-SCREEN] Return from a shown screen: no line or pause to end; ignored"
        return
      end
      drop_python("Jump") unless @py_task.nil?
      drop_line
      @pc = ending
      advance
    end

    # Takes the line, menu, pause, input or called screen on show down
    # without running on.
    def drop_line
      @waiting = false
      @pausing = false
      @say.visible = false
      @center.visible = false
      @side.visible = false unless @side.nil?
      @say_pages = nil
      @say_stages = nil
      @say_wait = nil
      @reveal_page = nil
      unless @screen_call.nil?
        view = @screen_call
        @screen_call = nil
        view.dispose
      end
      unless @text_input.nil?
        [@text_input[2], @text_input[4]].compact.each { |w| w.dispose }
        @text_input = nil
      end
      unless @choices_win.nil?
        @choices_win.dispose
        @choices_win = nil
        hide_caption
      end
      @menu_end = nil
    end

    # renpy.call_screen(name, *args, **kwargs): waits; what the screen
    # returns is its value.
    def python_call_screen(src, scope)
      pos, kw = Renpy.call_values(src, scope)
      name = pos.shift
      drop_screen_options(kw, "renpy.call_screen")
      return false unless call_screen(name, nil, [pos, kw])
      @waiting = true
    end

    # Show, ShowTransient, ToggleScreen and Hide: the screen's name, the
    # transition, then what the screen takes.
    def screen_action(name, args, scope)
      srcs = args.reject { |a| a.match?(/\Atransition\s*=(?!=)/) }
      trans = args.find { |a| a.match?(/\Atransition\s*=(?!=)/) }
      trans = trans[(trans.index("=") + 1)..].strip unless trans.nil?
      trans = srcs.delete_at(1) if trans.nil? && srcs.size > 1 && !srcs[1].match?(/\A[A-Za-z_]\w*\s*=(?!=)/) && !srcs[1].start_with?("*")
      pos, kw = Renpy.call_values(srcs.join(", "), scope)
      scr = pos.shift || kw.delete("screen")
      scr = @action_view.name if scr.nil? && name == "Hide" && !@action_view.nil?
      unless scr.is_a?(String)
        $stderr.puts "[RENPY-SCREEN] #{name}: needs a screen name string"
        return
      end
      run_transition_call(["transition", scoped_transition(trans, scope), nil]) unless trans.nil? || trans == "None"
      return hide_screen(scr) if name == "Hide" || (name == "ToggleScreen" && @screens_shown.key?(scr))
      drop_screen_options(kw, name)
      show_screen(scr, nil, [pos, kw])
      (@transient ||= []).push(scr) if name == "ShowTransient"
    end

    # Screens shown for the interaction that ends now.
    def drop_transient
      return if @transient.nil?
      names = @transient
      @transient = nil
      names.each { |n| hide_screen(n) if @screens_shown.key?(n) }
    end

    # The options Ren'Py's own keywords (_layer, _zorder ..) give a screen.
    def drop_screen_options(kw, what)
      kw.keys.select { |k| k.start_with?("_") }.each do |k|
        $stderr.puts "[RENPY-SCREEN] #{what}: #{k}= not supported; ignored" unless k == "_transient"
        kw.delete(k)
      end
    end
  end
end
