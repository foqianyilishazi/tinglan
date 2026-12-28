import 'package:flutter/material.dart';

import 'app_preferences.dart';
import 'track.dart';

enum _Lang { zhHans, zhHant, en, ja }

/// Lightweight, strongly-typed localization with zero external codegen overhead.
class AppStrings {
  const AppStrings._(this._lang);

  final _Lang _lang;

  static const supportedLocales = [
    Locale('zh', 'CN'),
    Locale('zh', 'TW'),
    Locale('en', 'US'),
    Locale('ja', 'JP'),
  ];

  static AppStrings fromLocale(Locale? locale) {
    if (locale == null) return const AppStrings._(_Lang.zhHans);
    final code = locale.languageCode.toLowerCase();
    if (code == 'en') return const AppStrings._(_Lang.en);
    if (code == 'ja') return const AppStrings._(_Lang.ja);
    if (code == 'zh') {
      final script = locale.scriptCode?.toLowerCase();
      final country = locale.countryCode?.toUpperCase();
      if (script == 'hant' ||
          country == 'TW' ||
          country == 'HK' ||
          country == 'MO') {
        return const AppStrings._(_Lang.zhHant);
      }
      return const AppStrings._(_Lang.zhHans);
    }
    return const AppStrings._(_Lang.en);
  }

  static AppStrings of(BuildContext context) {
    final prefs = AppPreferencesScope.maybeOf(context);
    if (prefs != null) {
      return switch (prefs.language) {
        AppLanguage.zhHans => const AppStrings._(_Lang.zhHans),
        AppLanguage.zhHant => const AppStrings._(_Lang.zhHant),
        AppLanguage.en => const AppStrings._(_Lang.en),
        AppLanguage.ja => const AppStrings._(_Lang.ja),
        AppLanguage.system => fromLocale(Localizations.maybeLocaleOf(context)),
      };
    }
    return const AppStrings._(_Lang.zhHans);
  }

  String _t({
    required String zhHans,
    required String zhHant,
    required String en,
    required String ja,
  }) => switch (_lang) {
    _Lang.zhHans => zhHans,
    _Lang.zhHant => zhHant,
    _Lang.en => en,
    _Lang.ja => ja,
  };

  String qualitySource(MusicSource? source) {
    if (source == null) {
      return _t(
        zhHans: '暂无播放',
        zhHant: '暫無播放',
        en: 'Nothing playing',
        ja: '再生中の曲はありません',
      );
    }
    final label = source == MusicSource.local
        ? _t(zhHans: '本地', zhHant: '本機', en: 'Local', ja: 'ローカル')
        : source.label;
    return _t(
      zhHans: '音源 · $label',
      zhHant: '音源 · $label',
      en: 'Source · $label',
      ja: '音源 · $label',
    );
  }

  String get qualityUnknown => _t(
    zhHans: '暂无音质信息',
    zhHant: '暫無音質資訊',
    en: 'Quality unknown',
    ja: '音質情報なし',
  );
  String get qualityNote => _t(
    zhHans: '仅显示来源信息，不代表设备输出',
    zhHant: '僅顯示來源資訊，不代表裝置輸出',
    en: 'Source information only, not device output',
    ja: '音源の情報です。機器の出力とは異なります',
  );
  String gainTag(ReplayGain? value) {
    if (value == null) {
      return _t(
        zhHans: '本曲无增益标签，不调整音量',
        zhHant: '本曲無增益標籤，不調整音量',
        en: 'No gain tag. Volume stays unchanged.',
        ja: 'ゲイン情報がないため音量は変更されません',
      );
    }
    final track = value.trackGain != null;
    final name = _t(
      zhHans: track ? '单曲标签：' : '专辑标签：',
      zhHant: track ? '單曲標籤：' : '專輯標籤：',
      en: track ? 'Track gain: ' : 'Album gain: ',
      ja: track ? '曲のゲイン：' : 'アルバムのゲイン：',
    );
    return '$name${value.decibels.toStringAsFixed(2)} dB';
  }

  String get smoothToggle => _t(
    zhHans: '播放与暂停渐变',
    zhHant: '播放與暫停漸變',
    en: 'Fade on play and pause',
    ja: '再生・一時停止時のフェード',
  );
  String get smoothNote => _t(
    zhHans: '仅本次使用，手动暂停和继续时生效，不改变曲间衔接',
    zhHant: '僅本次使用，手動暫停和繼續時生效，不改變曲間銜接',
    en: 'This session only. Manual controls only, without changing track transitions.',
    ja: '今回の手動操作のみ。曲間のつながりは変わりません',
  );
  String get crossfade =>
      _t(zhHans: '曲间交叉淡化', zhHant: '曲間交叉淡化', en: 'Crossfade', ja: 'クロスフェード');
  String get mixNote => _t(
    zhHans: '本次顺序播放的本机与缓存歌曲，关闭 ReplayGain 后生效。0 秒关闭。',
    zhHant: '本次順序播放的本機與快取歌曲，關閉 ReplayGain 後生效。0 秒關閉。',
    en: 'Local and cached tracks in sequence this session, with ReplayGain off. Set to 0 to disable.',
    ja: '今回のローカル・キャッシュ曲の順次再生のみ。ReplayGain はオフに。0 秒で無効。',
  );
  String get wavEq => _t(
    zhHans: '均衡器 · 仅当前 WAV',
    zhHant: '等化器 · 僅目前 WAV',
    en: 'Equalizer · Current WAV only',
    ja: 'イコライザー · 現在の WAV のみ',
  );
  List<String> get eqBands => [
    _t(zhHans: '低频', zhHant: '低頻', en: 'Low', ja: '低音域'),
    _t(zhHans: '中频', zhHant: '中頻', en: 'Mid', ja: '中音域'),
    _t(zhHans: '高频', zhHant: '高頻', en: 'High', ja: '高音域'),
  ];
  String get applyEq => _t(
    zhHans: '应用并重载',
    zhHant: '套用並重新載入',
    en: 'Apply and reload',
    ja: '適用して再読み込み',
  );
  String get systemEq => _t(
    zhHans: '系统均衡器',
    zhHant: '系統等化器',
    en: 'System equalizer',
    ja: 'システムイコライザー',
  );
  String get eqUnavailable => _t(
    zhHans: '当前无法打开系统均衡器',
    zhHant: '目前無法開啟系統等化器',
    en: 'System equalizer unavailable',
    ja: 'システムイコライザーを開けません',
  );

  String get gainFailed => _t(
    zhHans: '调整播放增益失败',
    zhHant: '調整播放增益失敗',
    en: 'Could not adjust gain',
    ja: 'ゲインを変更できませんでした',
  );

  String get frequentMix =>
      _t(zhHans: '最近常听', zhHant: '最近常聽', en: 'On repeat', ja: '最近よく聴く曲');
  String get rediscoverMix =>
      _t(zhHans: '重温旧爱', zhHant: '重溫舊愛', en: 'Rediscover', ja: '久しぶりの曲');
  String get offlineMix =>
      _t(zhHans: '离线可听', zhHant: '離線可聽', en: 'Offline mix', ja: 'オフライン再生');

  // App & Navigation
  String get recentPlaylists => _t(
    zhHans: '最近歌单',
    zhHant: '最近歌單',
    en: 'Recent playlists',
    ja: '最近のプレイリスト',
  );
  String get recentlyAdded =>
      _t(zhHans: '最近添加', zhHant: '最近加入', en: 'Recently added', ja: '最近追加した項目');
  String playSelection(String title) => _t(
    zhHans: '播放$title',
    zhHant: '播放$title',
    en: 'Play $title',
    ja: '$titleを再生',
  );
  String get selectionFailed => _t(
    zhHans: '暂时无法加载歌曲，请稍后重试',
    zhHant: '暫時無法載入歌曲，請稍後重試',
    en: 'Could not load tracks. Try again later.',
    ja: '曲を読み込めません。後でもう一度お試しください',
  );
  String get emptySelection => _t(
    zhHans: '暂无可播放的歌曲',
    zhHant: '暫無可播放的歌曲',
    en: 'No playable tracks',
    ja: '再生できる曲がありません',
  );
  String get lastPlayed =>
      _t(zhHans: '上次播放', zhHant: '上次播放', en: 'Last played', ja: '前回の曲');
  String get continuePlayback =>
      _t(zhHans: '继续播放', zhHant: '繼續播放', en: 'Resume', ja: '再生を再開');
  String savedQueue(bool online, int count, String? time) => [
    if (time != null)
      _t(
        zhHans: '听到 $time',
        zhHant: '聽到 $time',
        en: 'At $time',
        ja: '$time まで再生',
      ),
    _t(
      zhHans: '${online ? '在线' : '离线'}队列 $count 首',
      zhHant: '${online ? '線上' : '離線'}佇列 $count 首',
      en: '${online ? 'Online' : 'Offline'} queue: $count ${count == 1 ? 'track' : 'tracks'}',
      ja: '${online ? 'オンライン' : 'オフライン'}キュー $count 曲',
    ),
  ].join(' · ');

  String get queueTitle =>
      _t(zhHans: '播放队列', zhHant: '播放佇列', en: 'Play queue', ja: '再生キュー');
  String get queueEmpty =>
      _t(zhHans: '队列已清空', zhHant: '佇列已清空', en: 'Queue cleared', ja: 'キューは空です');
  String get queueLocate => _t(
    zhHans: '定位当前歌曲',
    zhHant: '定位目前歌曲',
    en: 'Find current track',
    ja: '再生中の曲へ',
  );
  String get queueClose =>
      _t(zhHans: '关闭队列', zhHant: '關閉佇列', en: 'Close queue', ja: 'キューを閉じる');
  String get queueSearch =>
      _t(zhHans: '队列内搜索', zhHant: '佇列內搜尋', en: 'Search queue', ja: 'キュー内を検索');
  String get queueSearchHint => _t(
    zhHans: '歌名、歌手或专辑',
    zhHant: '歌名、歌手或專輯',
    en: 'Title, artist or album',
    ja: '曲名、アーティスト、アルバム',
  );
  String get queueSearchClear =>
      _t(zhHans: '清空队列搜索', zhHant: '清除佇列搜尋', en: 'Clear search', ja: '検索をクリア');
  String get queueSearchClose =>
      _t(zhHans: '关闭队列搜索', zhHant: '關閉佇列搜尋', en: 'Close search', ja: '検索を閉じる');
  String get queueNoMatch => _t(
    zhHans: '队列里没有匹配的歌曲',
    zhHant: '佇列中沒有符合的歌曲',
    en: 'No matching tracks in the queue.',
    ja: 'キューに一致する曲がありません',
  );
  String get queueActions =>
      _t(zhHans: '队列操作', zhHant: '佇列操作', en: 'Queue actions', ja: 'キューの操作');
  String get queueMoveNext => _t(
    zhHans: '移到下一首',
    zhHant: '移到下一首',
    en: 'Move to play next',
    ja: '次に再生する',
  );
  String get queueIsNext =>
      _t(zhHans: '已排为下一首', zhHant: '已排為下一首', en: 'Up next', ja: '次に再生予定');
  String get queueRemove => _t(
    zhHans: '从队列移除',
    zhHant: '從佇列移除',
    en: 'Remove from queue',
    ja: 'キューから削除',
  );
  String get queueReorder => _t(
    zhHans: '拖动排序',
    zhHant: '拖曳排序',
    en: 'Drag to reorder',
    ja: 'ドラッグして並べ替え',
  );
  String get queueStop =>
      _t(zhHans: '停止并清空', zhHant: '停止並清空', en: 'Stop and clear', ja: '停止して消去');
  String get queueStopTitle => _t(
    zhHans: '清空播放队列？',
    zhHant: '清空播放佇列？',
    en: 'Clear the play queue?',
    ja: '再生キューを消去しますか？',
  );
  String get queueStopWarning => _t(
    zhHans: '将停止播放并清除当前队列的续播进度。歌曲、歌单和播放历史都会保留。',
    zhHant: '將停止播放並清除目前佇列的續播進度。歌曲、歌單和播放記錄都會保留。',
    en: 'Playback will stop and the resume point for this queue will be cleared. Your tracks, playlists and history will stay intact.',
    ja: '再生を停止し、このキューの再生位置を消去します。曲、プレイリスト、再生履歴は残ります。',
  );

  String get queueOffline =>
      _t(zhHans: '离线', zhHant: '離線', en: 'Offline', ja: 'オフライン');
  String get offlineOnly =>
      _t(zhHans: '仅看离线歌曲', zhHant: '僅看離線歌曲', en: 'Offline only', ja: 'オフラインのみ');
  String get noOfflineSongs => _t(
    zhHans: '当前队列没有可离线播放的歌曲',
    zhHant: '目前佇列沒有可離線播放的歌曲',
    en: 'No offline tracks in this queue.',
    ja: 'このキューにオフラインの曲はありません',
  );
  String get offlineFileGone => _t(
    zhHans: '文件已移除，请重新下载或导入',
    zhHant: '檔案已移除，請重新下載或匯入',
    en: 'File missing. Download or import it again.',
    ja: 'ファイルがありません。再ダウンロードまたは再インポートしてください',
  );
  String get retryPlayback =>
      _t(zhHans: '重试', zhHant: '重試', en: 'Retry', ja: '再試行');
  String get loadingAudio =>
      _t(zhHans: '加载中…', zhHant: '載入中…', en: 'Loading…', ja: '読み込み中…');
  String get bufferingAudio =>
      _t(zhHans: '缓冲中…', zhHant: '緩衝中…', en: 'Buffering…', ja: 'バッファリング中…');

  String playbackHint(PlaybackIssue issue) => switch (issue) {
    PlaybackIssue.connection => _t(
      zhHans: issue.message,
      zhHant: '連線失敗，請檢查網路或伺服器',
      en: 'Check your network or server and retry.',
      ja: 'ネットワークやサーバーを確認してください',
    ),
    PlaybackIssue.timeout => _t(
      zhHans: '连接超时，请重试',
      zhHant: '連線逾時，請重試',
      en: 'Connection timed out. Retry.',
      ja: 'タイムアウトしました。再試行してください',
    ),
    PlaybackIssue.access => _t(
      zhHans: issue.message,
      zhHant: '無播放權限，請檢查帳號授權',
      en: 'Check your account’s playback permissions.',
      ja: 'アカウントの再生権限を確認してください',
    ),
    PlaybackIssue.account => _t(
      zhHans: issue.message,
      zhHant: '請連線至這首歌所屬的音樂服務',
      en: 'Connect to this track’s music service.',
      ja: 'この曲の音楽サービスに接続してください',
    ),
    PlaybackIssue.missing => _t(
      zhHans: issue.message,
      zhHant: '找不到檔案，請重新匯入',
      en: 'File missing. Import it again.',
      ja: 'ファイルがありません。再インポートしてください',
    ),
    PlaybackIssue.unavailable => _t(
      zhHans: '音源暂不可用，请换一首',
      zhHant: '音源暫時無法使用，請換一首',
      en: 'Track unavailable. Try another song.',
      ja: '再生できません。別の曲を選んでください',
    ),
    PlaybackIssue.server => _t(
      zhHans: issue.message,
      zhHant: '服務忙碌，請稍後重試',
      en: 'Service unavailable. Retry later.',
      ja: 'サービスを利用できません。後で再試行してください',
    ),
    PlaybackIssue.unknown => _t(
      zhHans: issue.message,
      zhHant: '播放失敗，請重試',
      en: 'Playback failed. Retry.',
      ja: '再生に失敗しました。再試行してください',
    ),
  };

  String get appName => _t(zhHans: '听澜', zhHant: '聽瀾', en: 'Tinglan', ja: '聴瀾');
  String get tabHome => _t(zhHans: '首页', zhHant: '首頁', en: 'Home', ja: 'ホーム');
  String get tabSearch =>
      _t(zhHans: '搜索', zhHant: '搜尋', en: 'Search', ja: '検索');
  String get tabLibrary =>
      _t(zhHans: '音乐库', zhHant: '音樂庫', en: 'Library', ja: 'ライブラリ');
  String get tabMine =>
      _t(zhHans: '我的', zhHant: '我的', en: 'Settings', ja: '設定');
  String get localAllMusic =>
      _t(zhHans: '全部音乐', zhHant: '全部音樂', en: 'All Music', ja: 'すべての曲');
  String get localFavorites =>
      _t(zhHans: '我喜欢', zhHant: '我喜歡', en: 'Favorites', ja: 'お気に入り');
  String get localCached =>
      _t(zhHans: '已缓存', zhHant: '已快取', en: 'Cached', ja: 'キャッシュ済み');
  String get localPlaylists =>
      _t(zhHans: '歌单', zhHant: '歌單', en: 'Playlists', ja: 'プレイリスト');

  String get startupError => _t(
    zhHans: '启动失败，请检查存储空间和音频服务后重新打开。',
    zhHant: '啟動失敗，請檢查儲存空間和音訊服務後重新開啟。',
    en: 'Could not start. Check your storage and audio services, then reopen the app.',
    ja: '起動できません。ストレージの空き容量とオーディオサービスを確認し、アプリを開き直してください。',
  );

  // CarPlay uses the same locale as the phone, even before it has a view.
  String get carRecent =>
      _t(zhHans: '最近', zhHant: '最近', en: 'Recent', ja: '最近再生した曲');
  String get carFavorites =>
      _t(zhHans: '收藏', zhHant: '收藏', en: 'Favorites', ja: 'お気に入り');
  String get carTrack => _t(zhHans: '歌曲', zhHant: '歌曲', en: 'Track', ja: '曲');
  String get carChooseLibrary => _t(
    zhHans: '请在停车后用 iPhone 选择曲库',
    zhHant: '請在停車後用 iPhone 選擇音樂庫',
    en: 'When parked, choose a library on iPhone.',
    ja: '停車後に iPhone でライブラリを選んでください',
  );
  String get carEmpty => _t(
    zhHans: '暂无可离线播放的歌曲',
    zhHant: '暫無可離線播放的歌曲',
    en: 'No tracks available offline.',
    ja: 'オフラインで再生できる曲がありません',
  );
  String get carUnavailable => _t(
    zhHans: '此内容暂不可用',
    zhHant: '此內容暫時無法使用',
    en: 'This item is unavailable.',
    ja: 'この項目は現在利用できません',
  );
  String get carStartupError => _t(
    zhHans: '启动失败，请停车后在 iPhone 上重新打开听澜',
    zhHant: '啟動失敗，請停車後在 iPhone 上重新開啟聽瀾',
    en: 'Could not start. When parked, reopen Tinglan on iPhone.',
    ja: '起動できません。停車後に iPhone で聴瀾を開き直してください',
  );

  // Common actions
  String get cancel =>
      _t(zhHans: '取消', zhHant: '取消', en: 'Cancel', ja: 'キャンセル');
  String get save => _t(zhHans: '保存', zhHant: '儲存', en: 'Save', ja: '保存');
  String get done => _t(zhHans: '完成', zhHant: '完成', en: 'Done', ja: '完了');
  String get reset =>
      _t(zhHans: '恢复默认', zhHant: '恢復預設', en: 'Reset', ja: 'リセット');
  String get clear => _t(zhHans: '清理', zhHant: '清理', en: 'Clear', ja: '削除');
  String get gotIt => _t(zhHans: '知道了', zhHant: '知道了', en: 'Got it', ja: '閉じる');
  String get open => _t(zhHans: '打开', zhHant: '開啟', en: 'Open', ja: '開く');
  String get quickSwitchService => _t(
    zhHans: '快速切换服务',
    zhHant: '快速切換服務',
    en: 'Quick Switch Service',
    ja: 'サービスを素早く切替',
  );
  String get switchServiceTooltip => _t(
    zhHans: '切换音乐服务',
    zhHant: '切換音樂服務',
    en: 'Switch Music Service',
    ja: '音楽サービスを切替',
  );
  String get downloadManager =>
      _t(zhHans: '下载管理', zhHant: '下載管理', en: 'Downloads', ja: 'ダウンロード管理');
  String get settingsTitle =>
      _t(zhHans: '设置', zhHant: '設定', en: 'Settings', ja: '設定');

  // Appearance & Theme
  String get appearanceTitle => _t(
    zhHans: '外观与主题',
    zhHant: '外觀與主題',
    en: 'Appearance & Theme',
    ja: '外観とテーマ',
  );
  String get themeModeTitle =>
      _t(zhHans: '明暗模式', zhHant: '明暗模式', en: 'Appearance Mode', ja: '外観モード');
  String themeModeLabel(ThemeMode mode) => switch (mode) {
    ThemeMode.system => _t(
      zhHans: '跟随系统',
      zhHant: '跟隨系統',
      en: 'System',
      ja: 'システム',
    ),
    ThemeMode.light => _t(zhHans: '浅色', zhHant: '淺色', en: 'Light', ja: 'ライト'),
    ThemeMode.dark => _t(zhHans: '深色', zhHant: '深色', en: 'Dark', ja: 'ダーク'),
  };
  String get themePaletteTitle =>
      _t(zhHans: '主题配色方案', zhHant: '主題配色方案', en: 'Theme Palette', ja: 'テーマカラー');
  String themePresetLabel(AppThemePreset preset) => switch (preset) {
    AppThemePreset.ocean => _t(
      zhHans: '听澜蓝',
      zhHant: '聽瀾藍',
      en: 'Ocean Blue',
      ja: 'オーシャンブルー',
    ),
    AppThemePreset.pine => _t(
      zhHans: '松影青',
      zhHant: '松影青',
      en: 'Pine Teal',
      ja: 'パインティール',
    ),
    AppThemePreset.sunset => _t(
      zhHans: '落霞橙',
      zhHant: '落霞橙',
      en: 'Sunset Coral',
      ja: 'サンセット',
    ),
    AppThemePreset.violet => _t(
      zhHans: '烟雨紫',
      zhHant: '煙雨紫',
      en: 'Misty Violet',
      ja: 'バイオレット',
    ),
    AppThemePreset.sakura => _t(
      zhHans: '绯樱粉',
      zhHant: '緋櫻粉',
      en: 'Sakura Rose',
      ja: 'サクラローズ',
    ),
    AppThemePreset.amber => _t(
      zhHans: '琥珀金',
      zhHant: '琥珀金',
      en: 'Warm Amber',
      ja: 'アンバーゴールド',
    ),
  };

  String get themeBackgroundTitle => _t(
    zhHans: '主题背景色',
    zhHant: '主題背景色',
    en: 'Theme Background',
    ja: 'テーマ背景色',
  );
  String get themeBackgroundHint => _t(
    zhHans: '选择艺术画布底色或自定义任意颜色，界面文字与卡片层级会自动适配对比度。',
    zhHant: '選擇藝術畫布底色或自訂任意顏色，介面文字與卡片層級會自動適配對比度。',
    en: 'Choose a canvas tint or custom color. Surface layers and text contrast adapt automatically.',
    ja: 'キャンバス背景色やカスタムカラーを選べます。文字やカードのコントラストは自動調整されます。',
  );
  String get defaultBackground =>
      _t(zhHans: '主题默认', zhHant: '主題預設', en: 'Theme Default', ja: 'テーマ既定');
  String get lightCanvases =>
      _t(zhHans: '浅色画布', zhHant: '淺色畫布', en: 'Light Canvases', ja: 'ライト背景');
  String get darkCanvases =>
      _t(zhHans: '深色画布', zhHant: '深色畫布', en: 'Dark Canvases', ja: 'ダーク背景');
  String get customBackgroundColor => _t(
    zhHans: '自定义背景色',
    zhHant: '自訂背景色',
    en: 'Custom Background',
    ja: 'カスタム背景色',
  );
  String get customColorPickerTitle => _t(
    zhHans: '调色盘与 Hex 色值',
    zhHant: '調色盤與 Hex 色值',
    en: 'Color Mixer & Hex',
    ja: 'カラー調整と Hex',
  );
  String get applyColor =>
      _t(zhHans: '应用背景色', zhHant: '套用背景色', en: 'Apply Color', ja: '背景色を適用');
  String get invalidHexError => _t(
    zhHans: '请输入 6 位十六进制色值，例如 #F6F1E9',
    zhHant: '請輸入 6 位十六進位色值，例如 #F6F1E9',
    en: 'Enter a 6-digit hex color such as #F6F1E9',
    ja: '#F6F1E9 のような6桁の16進カラーコードを入力してください',
  );
  String get hueLabel => _t(zhHans: '色相', zhHant: '色相', en: 'Hue', ja: '色相');
  String get saturationLabel =>
      _t(zhHans: '饱和度', zhHant: '飽和度', en: 'Saturation', ja: '彩度');
  String get lightnessLabel =>
      _t(zhHans: '明度', zhHant: '明度', en: 'Lightness', ja: '明度');
  String get previewCardTitle => _t(
    zhHans: '实时效果预览',
    zhHant: '即時效果預覽',
    en: 'Live Preview',
    ja: 'ライブプレビュー',
  );
  String get previewTrackTitle => _t(
    zhHans: '海风与钢琴',
    zhHant: '海風與鋼琴',
    en: 'Sea Breeze & Piano',
    ja: '海風とピアノ',
  );
  String get previewTrackSubtitle => _t(
    zhHans: '听澜 · 无损音频',
    zhHant: '聽瀾 · 無損音訊',
    en: 'Tinglan · Lossless Audio',
    ja: '聴瀾 · ロスレス音源',
  );
  String get dynamicBackdropTitle => _t(
    zhHans: '播放页动态封面背景',
    zhHant: '播放頁動態封面背景',
    en: 'Dynamic Cover Backdrop',
    ja: '再生画面の動的背景',
  );
  String get dynamicBackdropSubtitle => _t(
    zhHans: '根据当前歌曲封面自动晕染渐变光晕，关闭后使用纯净主题背景色',
    zhHant: '依據目前歌曲封面自動暈染漸層光暈，關閉後使用純淨主題背景色',
    en: 'Blend soft gradients from the active album cover, or disable for your solid theme background.',
    ja: '再生中のジャケット色から背景を演出します。オフにするとテーマ背景色をそのまま使います。',
  );
  String get appearanceResetDone => _t(
    zhHans: '已恢复默认外观设置',
    zhHant: '已恢復預設外觀設定',
    en: 'Appearance reset to defaults',
    ja: '外観設定を初期値に戻しました',
  );

  String backgroundPresetLabel(String id) => switch (id) {
    'rice_paper' => _t(
      zhHans: '宣纸白',
      zhHant: '宣紙白',
      en: 'Rice Paper',
      ja: '和紙ホワイト',
    ),
    'morning_mist' => _t(
      zhHans: '晨雾青',
      zhHant: '晨霧青',
      en: 'Morning Mist',
      ja: '朝霧ミスト',
    ),
    'glacier' => _t(zhHans: '冰川蓝', zhHant: '冰川藍', en: 'Glacier', ja: 'グレーシャー'),
    'soft_blush' => _t(
      zhHans: '淡樱粉',
      zhHant: '淡櫻粉',
      en: 'Soft Blush',
      ja: 'ペールローズ',
    ),
    'warm_linen' => _t(
      zhHans: '暖麦黄',
      zhHant: '暖麥黃',
      en: 'Warm Linen',
      ja: 'リネン',
    ),
    'lavender' => _t(zhHans: '丁香雾', zhHant: '丁香霧', en: 'Lavender', ja: 'ラベンダー'),
    'midnight_ink' => _t(
      zhHans: '深夜墨',
      zhHant: '深夜墨',
      en: 'Midnight Ink',
      ja: 'ミッドナイト',
    ),
    'pure_oled' => _t(
      zhHans: '纯黑 OLED',
      zhHant: '純黑 OLED',
      en: 'Pure OLED',
      ja: 'ピュア黒',
    ),
    'deep_teal' => _t(
      zhHans: '黛青夜',
      zhHant: '黛青夜',
      en: 'Deep Teal',
      ja: 'ディープティール',
    ),
    'twilight_plum' => _t(
      zhHans: '暮紫夜',
      zhHant: '暮紫夜',
      en: 'Twilight Plum',
      ja: 'トワイライト',
    ),
    'espresso' => _t(
      zhHans: '暖咖夜',
      zhHant: '暖咖夜',
      en: 'Espresso',
      ja: 'エスプレッソ',
    ),
    'forest_slate' => _t(
      zhHans: '苍松夜',
      zhHant: '蒼松夜',
      en: 'Forest Slate',
      ja: 'フォレスト',
    ),
    _ => id,
  };

  // Language
  String get languageTitle =>
      _t(zhHans: '语言', zhHant: '語言', en: 'Language', ja: '言語');
  String languageLabel(AppLanguage lang) => switch (lang) {
    AppLanguage.zhHans => '简体中文',
    AppLanguage.zhHant => '繁體中文',
    AppLanguage.en => 'English',
    AppLanguage.ja => '日本語',
    AppLanguage.system => _t(
      zhHans: '跟随系统',
      zhHant: '跟隨系統',
      en: 'Follow System',
      ja: 'システム言語',
    ),
  };

  // Playback & Lyrics preferences
  String get playbackPrefsTitle => _t(
    zhHans: '播放与歌词',
    zhHant: '播放與歌詞',
    en: 'Playback & Lyrics',
    ja: '再生と歌詞',
  );
  String get defaultRepeatTitle => _t(
    zhHans: '默认循环模式',
    zhHant: '預設循環模式',
    en: 'Default Repeat Mode',
    ja: '既定のリピート',
  );
  String repeatModeLabel(RepeatMode mode) => switch (mode) {
    RepeatMode.all => _t(
      zhHans: '列表循环',
      zhHant: '列表循環',
      en: 'Repeat All',
      ja: '全曲リピート',
    ),
    RepeatMode.one => _t(
      zhHans: '单曲循环',
      zhHant: '單曲循環',
      en: 'Repeat One',
      ja: '1曲リピート',
    ),
    RepeatMode.off => _t(
      zhHans: '顺序播放',
      zhHant: '順序播放',
      en: 'Play Once',
      ja: '順番に再生',
    ),
    RepeatMode.shuffle => _t(
      zhHans: '随机播放',
      zhHant: '隨機播放',
      en: 'Shuffle',
      ja: 'シャッフル',
    ),
  };
  String get lyricScaleTitle => _t(
    zhHans: '歌词字号缩放',
    zhHant: '歌詞字級縮放',
    en: 'Lyrics Text Size',
    ja: '歌詞の文字サイズ',
  );
  String get lyricPreviewLine => _t(
    zhHans: '海面微风起，旋律随潮声而来',
    zhHant: '海面微風起，旋律隨潮聲而來',
    en: 'A gentle sea breeze carries the melody',
    ja: '海風に乗ってメロディが届く',
  );
  String get preferImmersiveTitle => _t(
    zhHans: '默认展开沉浸歌词',
    zhHant: '預設展開沉浸歌詞',
    en: 'Open in Immersive Lyrics',
    ja: '没入歌詞を既定で開く',
  );
  String get preferImmersiveSubtitle => _t(
    zhHans: '进入全屏播放页时优先展示大字沉浸歌词视图',
    zhHant: '進入全螢幕播放頁時優先顯示大字沉浸歌詞檢視',
    en: 'Start the full-screen player directly in the focused lyrics view',
    ja: '再生画面を開いたときに没入歌詞ビューを優先表示します',
  );

  // Storage & Cleanup
  String get localMusicTitle =>
      _t(zhHans: '本机音乐', zhHant: '本機音樂', en: 'Local Music', ja: 'ローカル音楽');
  String localMusicSubtitle(int tracks, int favorites) => _t(
    zhHans: '$tracks 首歌曲 · $favorites 首喜欢',
    zhHant: '$tracks 首歌曲 · $favorites 首喜歡',
    en: '$tracks tracks · $favorites favorites',
    ja: '$tracks 曲 · お気に入り $favorites 曲',
  );
  String get storageCleanupTitle => _t(
    zhHans: '存储与缓存管理',
    zhHant: '儲存與快取管理',
    en: 'Storage & Cache',
    ja: 'ストレージとキャッシュ',
  );
  String get artworkCacheTitle => _t(
    zhHans: '专辑封面缓存',
    zhHant: '專輯封面快取',
    en: 'Artwork Cache',
    ja: 'ジャケットキャッシュ',
  );
  String artworkCacheCleared(String size) => _t(
    zhHans: '已清理封面缓存 $size',
    zhHant: '已清理封面快取 $size',
    en: 'Cleared $size of artwork cache',
    ja: 'ジャケットキャッシュ $size を削除しました',
  );
  String get artworkCacheEmpty => _t(
    zhHans: '封面缓存已清空',
    zhHant: '封面快取已清空',
    en: 'Artwork cache is already empty',
    ja: 'ジャケットキャッシュは空です',
  );
  String get recentHistoryTitle => _t(
    zhHans: '最近播放记录',
    zhHant: '最近播放紀錄',
    en: 'Recent Play History',
    ja: '再生履歴',
  );
  String recentHistoryCount(int count) => _t(
    zhHans: '共 $count 条本机播放记录',
    zhHant: '共 $count 筆本機播放紀錄',
    en: '$count local play records',
    ja: '$count 件のローカル再生履歴',
  );
  String get clearRecentHistoryDone => _t(
    zhHans: '已清空本机播放记录',
    zhHant: '已清空本機播放紀錄',
    en: 'Cleared recent play history',
    ja: '再生履歴を削除しました',
  );
  String get audioCacheSubtitle => _t(
    zhHans: '查看下载进度和已缓存歌曲',
    zhHant: '檢視下載進度與已快取歌曲',
    en: 'View active downloads and cached tracks',
    ja: 'ダウンロード進行状況とキャッシュ曲を表示',
  );
  String downloadingStatus(int count, String bytes) => _t(
    zhHans: '正在下载 $count 首 · $bytes',
    zhHant: '正在下載 $count 首 · $bytes',
    en: 'Downloading $count · $bytes',
    ja: '$count 曲をダウンロード中 · $bytes',
  );

  // Service & Startup & Gateway
  String get switchServiceTitle => _t(
    zhHans: '切换音乐服务',
    zhHant: '切換音樂服務',
    en: 'Switch Music Service',
    ja: '音楽サービスを切替',
  );
  String get resumeLastServiceTitle => _t(
    zhHans: '启动时打开上次服务',
    zhHant: '啟動時開啟上次服務',
    en: 'Reopen Last Service on Launch',
    ja: '起動時に前回のサービスを開く',
  );
  String get resumeManualSubtitle => _t(
    zhHans: '每次启动时手动选择音乐来源。',
    zhHant: '每次啟動時手動選擇音樂來源。',
    en: 'Choose a music source manually on every launch.',
    ja: '起動ごとに音楽ソースを手動で選択します。',
  );
  String get resumeLocalSubtitle => _t(
    zhHans: '直接打开本地音乐，不会自动播放。',
    zhHant: '直接開啟本機音樂，不會自動播放。',
    en: 'Open local music directly without auto-playing.',
    ja: '自動再生せずにローカル音楽を直接開きます。',
  );
  String get resumeOnlineSubtitle => _t(
    zhHans: '公开或已记住登录的服务会尝试自动连接，需要验证时打开登录页。不会自动播放。',
    zhHant: '公開或已記住登入的服務會嘗試自動連線，需要驗證時開啟登入頁。不會自動播放。',
    en: 'Public or remembered services reconnect automatically without auto-playing.',
    ja: '公開または保存済みのサービスに自動接続します（自動再生はしません）。',
  );
  String get resumeSaveFailed => _t(
    zhHans: '启动偏好保存失败，请检查存储空间',
    zhHant: '啟動偏好儲存失敗，請檢查儲存空間',
    en: 'Failed to save startup preference. Check available storage.',
    ja: '起動設定の保存に失敗しました。空き容量を確認してください。',
  );
  String get prefSaveFailed => _t(
    zhHans: '偏好保存失败，请检查存储空间',
    zhHant: '偏好儲存失敗，請檢查儲存空間',
    en: 'Failed to save preference. Check available storage.',
    ja: '設定の保存に失敗しました。空き容量を確認してください。',
  );
  String get gatewayTitle => _t(
    zhHans: '授权网关',
    zhHant: '授權閘道',
    en: 'Authorized Gateway',
    ja: '認証ゲートウェイ',
  );
  String get gatewayUnset => _t(
    zhHans: '未设置 · 仅使用本地音乐',
    zhHant: '未設定 · 僅使用本機音樂',
    en: 'Not set · Local music only',
    ja: '未設定 · ローカル音楽のみ',
  );
  String get privacyLocalNote => _t(
    zhHans: '当前仅使用本机音乐和已缓存的歌曲。',
    zhHant: '目前僅使用本機音樂與已快取的歌曲。',
    en: 'Currently using only local and cached tracks.',
    ja: '現在はローカル曲とキャッシュ曲のみを使用しています。',
  );
  String get privacyOnlineNote => _t(
    zhHans: '在线搜索和播放时，音乐服务会收到关键词或曲目编号。听澜不上传本地曲库。',
    zhHant: '線上搜尋和播放時，音樂服務會收到關鍵字或曲目編號。聽瀾不上傳本機曲庫。',
    en: 'Online search and playback send only queries or track IDs. Tinglan never uploads your local library.',
    ja: 'オンライン検索や再生時は検索語や曲IDのみ送信され、ローカル曲庫はアップロードされません。',
  );

  // Desktop Panels & Shortcuts & About
  String get desktopFloatingTitle => _t(
    zhHans: '系统悬浮播放器',
    zhHant: '系統懸浮播放器',
    en: 'System Floating Player',
    ja: 'フローティングプレイヤー',
  );
  String get desktopFloatingSubtitle => _t(
    zhHans: '在桌面置顶显示紧凑播放控制，切换窗口不遮挡',
    zhHant: '在桌面置頂顯示精簡播放控制，切換視窗不遮擋',
    en: 'Always-on-top compact desktop playback controls',
    ja: 'デスクトップ最前面にコンパクトな再生操作を表示',
  );
  String get desktopLyricsTitle =>
      _t(zhHans: '桌面歌词', zhHant: '桌面歌詞', en: 'Desktop Lyrics', ja: 'デスクトップ歌詞');
  String get desktopLyricsSubtitle => _t(
    zhHans: '在桌面悬浮显示当前与下一句歌词，悬停可拖动或锁定',
    zhHant: '在桌面懸浮顯示目前與下一句歌詞，懸停可拖曳或鎖定',
    en: 'Floating live lyrics overlay with drag and lock support',
    ja: '現在と次の歌詞をデスクトップに重ねて表示',
  );
  String get desktopLyricsLockTitle => _t(
    zhHans: '锁定桌面歌词',
    zhHant: '鎖定桌面歌詞',
    en: 'Lock Desktop Lyrics',
    ja: 'デスクトップ歌詞をロック',
  );
  String get desktopLyricsLockSubtitle => _t(
    zhHans: '开启后鼠标穿透歌词不干扰其他窗口，可随时在此解锁',
    zhHant: '開啟後滑鼠穿透歌詞不干擾其他視窗，可隨時在此解鎖',
    en: 'Click-through overlay that never blocks other apps',
    ja: 'オンにすると歌詞がマウス操作を透過します',
  );
  String get shortcutsTitle => _t(
    zhHans: '播放快捷键',
    zhHant: '播放快捷鍵',
    en: 'Playback Shortcuts',
    ja: '再生ショートカット',
  );
  String shortcutsBody(String key) => _t(
    zhHans:
        '空格　播放或暂停\n'
        '$key + ← / →　上一首或下一首\n'
        '$key + ↑ / ↓　音量加减 5%\n'
        '$key + Shift + M　静音或恢复\n\n'
        '在主界面和播放页使用，只调节听澜的音量。',
    zhHant:
        '空白鍵　播放或暫停\n'
        '$key + ← / →　上一首或下一首\n'
        '$key + ↑ / ↓　音量加減 5%\n'
        '$key + Shift + M　靜音或恢復\n\n'
        '在主介面與播放頁使用，只調整聽瀾的音量。',
    en:
        'Space   Play or Pause\n'
        '$key + ← / →   Previous or Next track\n'
        '$key + ↑ / ↓   Volume ±5%\n'
        '$key + Shift + M   Mute or Unmute\n\n'
        'Works across the main shell and player without changing system volume.',
    ja:
        'Space　再生 / 一時停止\n'
        '$key + ← / →　前の曲 / 次の曲\n'
        '$key + ↑ / ↓　音量 ±5%\n'
        '$key + Shift + M　ミュート切替\n\n'
        'メイン画面と再生画面で利用でき、聴瀾の音量のみを調整します。',
  );
  String get aboutTitle =>
      _t(zhHans: '关于 听澜', zhHant: '關於 聽瀾', en: 'About Tinglan', ja: '聴瀾について');
  String get aboutLegalese => _t(
    zhHans: '个人跨平台音乐播放器 · 本地优先、无账号追踪、凭据仅存系统安全存储。',
    zhHant: '個人跨平台音樂播放器 · 本機優先、無帳號追蹤、憑證僅存系統安全儲存。',
    en: 'Personal cross-platform music player · Local-first, no account tracking, credentials kept in OS secure storage.',
    ja: '個人向けクロスプラットフォーム音楽プレイヤー · ローカル優先、アカウント追跡なし、認証情報はOS安全領域に保存。',
  );

  // Player controls
  String get floatingMiniPlayer => _t(
    zhHans: '悬浮迷你播放器',
    zhHant: '懸浮迷你播放器',
    en: 'Floating Mini Player',
    ja: 'フローティングミニプレイヤー',
  );
  String get dockMiniPlayer => _t(
    zhHans: '停靠到底栏',
    zhHant: '停靠到底欄',
    en: 'Dock to Bottom Bar',
    ja: '下部バーに固定',
  );
  String get desktopPanelsMenu => _t(
    zhHans: '桌面悬浮与歌词',
    zhHant: '桌面懸浮與歌詞',
    en: 'Desktop Overlay & Lyrics',
    ja: 'デスクトップ表示と歌詞',
  );
  String get immersiveLyricsTooltip =>
      _t(zhHans: '沉浸歌词', zhHant: '沉浸歌詞', en: 'Immersive Lyrics', ja: '没入歌詞');
  String get exitImmersiveLyricsTooltip => _t(
    zhHans: '退出沉浸歌词',
    zhHant: '退出沉浸歌詞',
    en: 'Exit Immersive Lyrics',
    ja: '没入歌詞を閉じる',
  );
  String get backToCurrentLine => _t(
    zhHans: '回到当前句',
    zhHant: '回到目前句',
    en: 'Jump to Current Line',
    ja: '現在の行へ戻る',
  );
  String get listenNow =>
      _t(zhHans: '现在就听', zhHant: '現在就聽', en: 'Listen Now', ja: '今すぐ聴く');
  String get folderTitle =>
      _t(zhHans: '文件夹', zhHant: '資料夾', en: 'Folders', ja: 'フォルダ');
  String get importLabel =>
      _t(zhHans: '导入', zhHant: '匯入', en: 'Import', ja: '取り込み');
  String get searchLibrary =>
      _t(zhHans: '搜索曲库', zhHant: '搜尋曲庫', en: 'Search Library', ja: 'ライブラリ検索');
  String get onlineHistoryTooltip => _t(
    zhHans: '在线播放记录',
    zhHant: '線上播放紀錄',
    en: 'Online History',
    ja: 'オンライン再生履歴',
  );
  String allMusicCount(int count) => _t(
    zhHans: '全部音乐 · $count',
    zhHant: '全部音樂 · $count',
    en: 'All Music · $count',
    ja: 'すべての曲 · $count',
  );
  String get appearanceSummaryDefault =>
      _t(zhHans: '默认底色', zhHant: '預設底色', en: 'Default Canvas', ja: '標準背景');
  String get appearanceSummaryCustom =>
      _t(zhHans: '自定义底色', zhHant: '自訂底色', en: 'Custom Canvas', ja: 'カスタム背景');
  String get storageSectionTitle => _t(
    zhHans: '缓存与记录',
    zhHant: '快取與紀錄',
    en: 'Cache & History',
    ja: 'キャッシュと履歴',
  );
  String get clearActionConfirmTitle =>
      _t(zhHans: '确认清理', zhHant: '確認清理', en: 'Confirm Clear', ja: '削除の確認');
  String get clearRecentHistoryConfirm => _t(
    zhHans: '清空本机最近播放记录？不会删除歌曲、歌单或已缓存音频。',
    zhHant: '清空本機最近播放紀錄？不會刪除歌曲、歌單或已快取音訊。',
    en: 'Clear local recent play history? Your tracks, playlists, and cached audio will not be affected.',
    ja: 'ローカルの再生履歴を削除しますか？曲、プレイリスト、キャッシュ済み音声は削除されません。',
  );
  String get audioCacheManageTitle => _t(
    zhHans: '音频缓存与下载队列',
    zhHant: '音訊快取與下載佇列',
    en: 'Audio Cache & Downloads',
    ja: '音声キャッシュとダウンロード',
  );
  String get audioCacheNote => _t(
    zhHans: '清理封面缓存或播放记录不会影响歌单、喜欢与已保存歌词。',
    zhHant: '清理封面快取或播放紀錄不會影響歌單、喜歡與已儲存歌詞。',
    en: 'Clearing artwork cache or play history never affects playlists, favorites, or saved lyrics.',
    ja: 'ジャケットキャッシュや履歴を削除しても、プレイリスト・お気に入り・歌詞は保持されます。',
  );
  String get collapsePlayerTooltip => _t(
    zhHans: '收起播放器',
    zhHant: '收合播放器',
    en: 'Collapse Player',
    ja: 'プレイヤーを閉じる',
  );
}

extension AppStringsContext on BuildContext {
  AppStrings get l10n => AppStrings.of(this);
}
