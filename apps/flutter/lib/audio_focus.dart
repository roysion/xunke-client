/// 全局音频焦点：页面跳转时统一暂停所有在播声音，避免"离开直播间还在响"。
class AudioFocus {
  AudioFocus._();

  static final Set<void Function()> _pausers = {};

  static void register(void Function() pause) => _pausers.add(pause);

  static void unregister(void Function() pause) => _pausers.remove(pause);

  static void pauseAll() {
    for (final p in List.of(_pausers)) {
      try {
        p();
      } catch (_) {}
    }
  }
}
