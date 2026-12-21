part of 'now_playing.dart';

extension _PlayerContext on BuildContext {
  _PlayerLabels get labels =>
      _PlayerLabels(prefs.language.locale ?? Localizations.localeOf(this));
}

class _PlayerLabels {
  const _PlayerLabels(this.locale);
  final Locale locale;

  String _t(String hans, String hant, String en, String ja) =>
      switch (locale.languageCode) {
        'zh'
            when locale.scriptCode == 'Hant' ||
                const {'TW', 'HK', 'MO'}.contains(locale.countryCode) =>
          hant,
        'zh' => hans,
        'ja' => ja,
        _ => en,
      };

  String get expand => _t('展开播放器', '展開播放器', 'Expand player', 'プレイヤーを開く');
  String get output => _t('投放到音箱', '投放至喇叭', 'Cast to speaker', 'スピーカーにキャスト');
  String get quality =>
      _t('音质与音量均衡', '音質與音量平衡', 'Audio quality & gain', '音質と音量調整');
  String get more => _t('更多操作', '更多操作', 'More actions', 'その他の操作');
  String get options => _t('歌曲选项', '歌曲選項', 'Track options', '曲のオプション');
  String origin(MusicSource source) => switch (source) {
    MusicSource.local => _t('本地', '本機', 'Local', 'ローカル'),
    MusicSource.subsonic => _t('服务器', '伺服器', 'Server', 'サーバー'),
    _ => source.label,
  };
  String get like => _t('喜欢', '喜歡', 'Like', 'お気に入りに追加');
  String get unlike => _t('取消喜欢', '取消喜歡', 'Unlike', 'お気に入りから削除');
  String get timer => _t('睡眠定时', '睡眠定時', 'Sleep timer', 'スリープタイマー');
  String get cancelTimer => _t('取消定时', '取消定時', 'Cancel timer', 'タイマーを解除');
  String get after => _t('播完当前歌曲', '播完目前歌曲', 'After this track', 'この曲の終了時');
  String minutes(int n) => _t('$n 分钟', '$n 分鐘', '$n min', '$n 分');
  String? status(QueuePlayer player) {
    if (player.sleepAfterTrack) {
      return _t('播完本首暂停', '播完本首暫停', 'Pause after track', '曲の終了時に一時停止');
    }
    final time = player.sleepDeadline?.toLocal();
    if (time == null) return null;
    String digits(int n) => n.toString().padLeft(2, '0');
    final at = '${digits(time.hour)}:${digits(time.minute)}';
    return _t('$at 暂停', '$at 暫停', 'Pause at $at', '$at に一時停止');
  }

  String get source => _t('源文件', '來源檔案', 'Source file', '音源ファイル');
  String get mode => _t('切换播放模式', '切換播放模式', 'Change playback mode', '再生モードを変更');
  String get queue => _t('队列', '佇列', 'Queue', 'キュー');
  String get empty => _t('队列已清空', '佇列已清空', 'Queue cleared', 'キューは空です');
  String get play => _t('播放', '播放', 'Play', '再生');
  String get pause => _t('暂停', '暫停', 'Pause', '一時停止');
  String get next => _t('下一首', '下一首', 'Next track', '次の曲');
  String get previous => _t('上一首', '上一首', 'Previous track', '前の曲');
  String get loading =>
      _t('正在加载歌词…', '正在載入歌詞…', 'Loading lyrics…', '歌詞を読み込み中…');
  String get noLyrics => _t('暂无歌词', '暫無歌詞', 'No lyrics', '歌詞なし');
  String get importLyrics => _t('导入歌词', '匯入歌詞', 'Import lyrics', '歌詞を取り込む');
  String get retryLyrics => _t('重试歌词', '重試歌詞', 'Retry lyrics', '再試行');
}
