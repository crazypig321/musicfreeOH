import { pasteboard } from '@kit.BasicServicesKit';
import { SegmentButtonV2Items, CapsuleSegmentButtonV2, LengthMetrics, ColorMetrics,
  TabSegmentButtonV2,
  SegmentButtonV2ItemOptions} from '@kit.ArkUI';
import { ArtworkCache } from '../utils/ArtworkCache';
import { ShareUtils } from '../utils/ShareUtils';
import { HarmonyShareSend } from '../sharereceive/HarmonyShareSend';
import { AVCastPicker, AVCastPickerState } from '@kit.AVSessionKit';
import { MusicItem, QualityKey, QUALITY_KEYS, LyricSource } from '../common/model/MediaTypes';
import { CommentItem, CommentsResult } from '../common/model/SheetTypes';
import { CommentDataSource } from '../common/model/CommentDataSource';
import { PlayState, playerEngine } from '../core/PlayerEngine';
import { MusicRepeatMode } from '../common/Consts';
import { musicSheet } from '../core/MusicSheet';
import { trackPlayer } from '../core/TrackPlayer';
import { lyricManager, LyricState } from '../core/LyricManager';
import { floatLyricManager } from '../core/FloatLyricManager';
import { mediaSession } from '../core/MediaSession';
import { ParsedLrcItem, LyricWord } from '../utils/LyricParser';
  import { MediaUtils } from '../utils/MediaUtils';
  import { FileUtils } from '../utils/FileUtils';
import { CoverSearch } from '../utils/CoverSearch';
import { MediaExtra } from '../core/MediaExtra';
import { appState } from '../entryability/AppState';
import { playerAnim, PlayerExpandAnimController } from '../utils/PlayerExpandAnim';
import { QueueSheet } from '../view/QueueSheet';
import { MusicOptionsSheet } from '../view/MusicOptionsSheet';
import { pluginManager } from '../plugin/PluginManager';
import { downloader } from '../core/Downloader';
import { appConfig, ConfigKeys } from '../core/AppConfig';
import { localMusicSheet, downloadedSheet } from '../core/LocalMusicSheet';
import { moodMode } from '../core/MoodMode';
  import { DialogManager } from '../utils/DialogUtils';
  import { LyricSearch } from '../utils/LyricSearch';
import { LyricView } from '../view/LyricView';
import { EqualizerSheet } from '../view/EqualizerSheet';
import { EqualizerManager } from '../core/EqualizerManager';
import { AudioEnhanceManager, AudioEnhanceState } from '../audioenhance/AudioEnhanceManager';
import { contentMaxWidthVp, isLandscapeLayout as isLandscapeBreakpoint, sheetPreferType, sheetTopAvoidVp, useSidebarLayout } from '../utils/BreakpointUtils';
import { CommonBlur, CommonLoading } from '../view/CommonCom';
import { showUiToast, formatDuration, sliderImmersiveModifier, sheetImmersiveModifier } from '../utils/UiUtils';
import { hdsEffect } from '@kit.UIDesignKit';
import { MenuOptionEntry, OptionsMenuBuilder } from '../view/OptionsMenu';

/** 歌词字体大小档位标签与缩放（下标对应 appConfig lyric.fontSize） */
const LYRIC_FONT_LABELS: Array<string> = ['小', '标准', '大', '特大'];
const LYRIC_FONT_SCALES: Array<number> = [0.85, 1, 1.15, 1.3];

/** 歌词模式操作按钮/面板行描述（ForEach 数据源） */
class LyricAction {
  icon: Resource;
  label: string;
  highlight: boolean;
  onTap: () => void;

  constructor(icon: Resource, label: string, onTap: () => void, highlight: boolean = false) {
    this.icon = icon;
    this.label = label;
    this.onTap = onTap;
    this.highlight = highlight;
  }
}

/** 播放页底部功能按钮描述（图标/颜色随状态实时计算，ForEach 数据源） */
class BottomAction {
  icon: Resource;
  label: string;
  iconColor: ResourceColor;
  textColor: ResourceColor;
  /** 状态标记（拼入 ForEach key，状态翻转时强制重建节点以刷新配色） */
  stateKey: string;
  onTap: () => void;

  constructor(icon: Resource, label: string, iconColor: ResourceColor, textColor: ResourceColor,
    onTap: () => void, stateKey: string = '') {
    this.icon = icon;
    this.label = label;
    this.iconColor = iconColor;
    this.textColor = textColor;
    this.onTap = onTap;
    this.stateKey = stateKey;
  }
}

/**
 * 全屏播放页（结构参考官方多设备音乐最佳实践）：
 * 顶部栏（收起/分享）+ 封面区（左滑/点击进歌词）+ 当前行歌词 + 进度条
 * + 播放控制（循环/上一首/播放/下一首/队列）+ 底部功能（收藏/下载/评论/音质/音效/更多）
 * 背景为当前封面高斯模糊 + 主题色蒙层
 */
@ComponentV2
export struct PlayerPage {
  /** 当前激活的半模态 sheet 类型 */
  static readonly SHEET_NONE: number = 0;
  static readonly SHEET_QUEUE: number = 1;
  static readonly SHEET_COMMENTS: number = 2;
  static readonly SHEET_LYRIC_MORE: number = 3;
  static readonly SHEET_LYRIC_EDITOR: number = 4;
  @Local isForegroundBlur: boolean = false;
  @Local currentMusic: MusicItem | null = null;
  @Local isPlaying: boolean = false;
  /** 切歌拉源中（播放键转圈） */
  @Local sourceLoading: boolean = false;
  @Local currentPosition: number = 0;
  @Local duration: number = 0;
  @Local repeatMode: MusicRepeatMode = MusicRepeatMode.QUEUE;
  @Local isFavorited: boolean = false;
  @Local lyricLoading: boolean = true;
  @Local currentLyric: ParsedLrcItem | null = null;
  /** 完整歌词列表（歌词模式下滚动展示） */
  @Local lyrics: Array<ParsedLrcItem> = [];
  /** 是否含翻译 */
  @Local hasTranslation: boolean = false;
  /** 翻译显示开关（含翻译时生效，持久化） */
  @Local showTranslation: boolean = appConfig.getLyricShowTranslation();
  /** 是否含音译（罗马音） */
  @Local hasRomanization: boolean = false;
  /** 音译显示开关（含音译时生效，持久化） */
  @Local showRomanization: boolean = appConfig.getLyricShowRomanization();
  /** 歌词字体大小档位（0 小 / 1 标准 / 2 大 / 3 特大，持久化） */
  @Local lyricFontIndex: number = appConfig.getLyricFontSize();
  /** 歌词对齐方式：left / center / right（默认居中，持久化） */
  @Local lyricAlignment: string = appConfig.getLyricAlignment();
  /** 歌词对齐菜单开关（bindMenu isShow） */
  @Local showLyricAlignMenu: boolean = false;
  /** 歌词模式（点击封面或左滑进入，歌词区右滑返回封面） */
  @Local showLyric: boolean = false;
  /** 当前激活的半模态（0=无） */
  @Local activeSheet: number = PlayerPage.SHEET_NONE;
  /** sheet 是否可见（关闭动画期间保持 true，内容不闪空） */
  @Local isSheetVisible: boolean = false;
  /** 「更多」歌曲操作半模态（复用搜索页组件） */
  @Local showMore: boolean = false;
  /** 均衡器半模态 */
  @Local showEqSheet: boolean = false;
  /** 均衡器开启状态副本（EQ 按钮高亮） */
  @Local eqOn: boolean = EqualizerManager.getInstance().enabled;
  /** 当前播放音质副本（时间行中间音质入口文案） */
  @Local currentQuality: QualityKey = trackPlayer.quality;
  /** 当前音源音频格式（从实际播放地址扩展名解析，如 FLAC；未知为空） */
  @Local currentFormat: string = '';
  @Local comments: Array<CommentItem> = [];
  @Local commentsLoading: boolean = false;
  @Local commentsEnded: boolean = false;
  /** 评论懒加载数据源（与 comments 同步） */
  private commentSource: CommentDataSource = new CommentDataSource();
  /** 音效开关 */
  @Local audioEffectOn: boolean = true;
  /** 空间音频生效中（标题旁标签展示用） */
  @Local spatialAudioOn: boolean = false;
  /** 用户拖动进度条期间不回写进度事件 */
  @Local isSeeking: boolean = false;
  @Local currIndex: number = 0
  private commentsPage: number = 1;
  /** 评论请求序号：仅采纳最新一次请求的结果 */
  private commentsReqId: number = 0;
  /** 当前歌词原文（复制/编辑歌词用） */
  private lyricRawLrc: string = '';
  /** 当前歌词翻译（下载歌词用） */
  private lyricTranslation: string = '';
  /** 歌词「更多」半模态（复制/编辑歌词、悬浮歌词设置） */
  /** 编辑歌词文本 */
  @Local lyricEditText: string = '';
  private offCurrent: () => void = (): void => {
  };
  private offState: () => void = (): void => {
  };
  private offLoading: () => void = (): void => {
  };
  private offProgress: () => void = (): void => {
  };
  private offRepeatMode: () => void = (): void => {
  };
  private offLyricState: () => void = (): void => {
  };
  private offCurrentLyric: () => void = (): void => {
  };
  private offFavorite: () => void = (): void => {
  };
  private offQuality: () => void = (): void => {
  };
  private offSourceLoaded: () => void = (): void => {
  };
  private offSpatialAudio: () => void = (): void => {
  };

  aboutToAppear(): void {
    // 碰一碰/隔空手势分享当前歌曲（仅播放页可见期间生效）
    HarmonyShareSend.start((): MusicItem | null => trackPlayer.currentMusic);
    let itemOptions: SegmentButtonV2ItemOptions[] = [
      { text: '封面' },
      { text: '歌词' }
    ];
    this.currentMusic = trackPlayer.currentMusic;
    this.isPlaying = trackPlayer.playState === PlayState.Playing;
    this.sourceLoading = trackPlayer.sourceLoading;
    const progress = trackPlayer.getProgress();
    this.currentPosition = progress.position;
    this.duration = progress.duration;
    this.repeatMode = trackPlayer.repeatMode;
    this.audioEffectOn = playerEngine.audioEffectEnabled;
    this.refreshFavorite();
    this.syncLyricState(lyricManager.lyricState);
    this.currentLyric = lyricManager.currentLyricItem;

    this.offCurrent = trackPlayer.onCurrentMusicChanged((music: MusicItem | null) => {
      this.currentMusic = music;
      this.currentPosition = 0;
      this.refreshFavorite();
    });
    this.offState = trackPlayer.onPlayStateChanged((state: PlayState) => {
      this.isPlaying = state === PlayState.Playing;
    });
    this.offLoading = trackPlayer.onSourceLoadingChanged((loading: boolean) => {
      this.sourceLoading = loading;
    });
    // 播放队列 sheet 等其他入口切换播放方式时同步本页按钮
    this.offRepeatMode = trackPlayer.onRepeatModeChanged((mode: MusicRepeatMode) => {
      this.repeatMode = mode;
    });
    // 冷启动恢复/自动换源后实际音质变化时同步音质入口文案
    this.offQuality = trackPlayer.onQualityChanged((quality: QualityKey) => {
      this.currentQuality = quality;
    });
    // 初始快照：恢复链可能已加载完音源（页面稍后才打开）
    this.currentFormat = PlayerPage.audioFormatFromUrl(playerEngine.loadedUrl);
    // 实际播放地址切换（切歌/切音质/恢复）时刷新音频格式
    this.offSourceLoaded = trackPlayer.onSourceLoaded((url: string) => {
      this.currentFormat = PlayerPage.audioFormatFromUrl(url);
    });
    // 空间音频开关或输出设备变化时同步标题旁标签
    this.syncSpatialAudioState();
    this.offSpatialAudio = AudioEnhanceManager.getInstance()
      .onChanged((state: AudioEnhanceState): void => {
        this.applySpatialAudioState(state);
      });
    this.offProgress = trackPlayer.onProgressChanged((position: number, duration: number) => {
      if (duration > 0) {
        this.duration = duration;
      }
      if (!this.isSeeking) {
        this.currentPosition = position;
      }
    });
    this.offLyricState = lyricManager.onLyricStateChanged((state: LyricState) => {
      this.syncLyricState(state);
    });
    this.offCurrentLyric = lyricManager.onCurrentLyricChanged((item: ParsedLrcItem | null) => {
      this.currentLyric = item;
    });
    // 通知栏收藏状态变化时同步本页收藏按钮
    this.offFavorite = mediaSession.onFavoriteChanged(() => {
      this.refreshFavorite();
    });
    // 收起完成时重置歌词态，保证下次展开时封面占位可测量
    playerAnim.onCollapsed = (): void => {
      this.showLyric = false;
      this.currIndex = 0
    };
  }

  aboutToDisappear(): void {
    HarmonyShareSend.stop();
    playerAnim.onCollapsed = null;
    this.offCurrent();
    this.offState();
    this.offLoading();
    this.offProgress();
    this.offRepeatMode();
    this.offLyricState();
    this.offCurrentLyric();
    this.offFavorite();
    this.offQuality();
    this.offSourceLoaded();
    this.offSpatialAudio();
  }

  /** 从播放地址解析音频格式扩展名（去查询串/锚点后取最后一段的扩展名；无法识别返回空） */
  private static audioFormatFromUrl(url: string): string {
    if (url.length === 0) {
      return '';
    }
    let clean = url;
    const queryIdx = clean.indexOf('?');
    if (queryIdx >= 0) {
      clean = clean.substring(0, queryIdx);
    }
    const hashIdx = clean.indexOf('#');
    if (hashIdx >= 0) {
      clean = clean.substring(0, hashIdx);
    }
    const slashIdx = clean.lastIndexOf('/');
    const name = slashIdx >= 0 ? clean.substring(slashIdx + 1) : clean;
    const dotIdx = name.lastIndexOf('.');
    if (dotIdx <= 0 || dotIdx === name.length - 1) {
      return '';
    }
    const ext = name.substring(dotIdx + 1).toUpperCase();
    // 超长"扩展名"多为路径片段/会话 ID 等垃圾数据，不展示
    if (ext.length > 5) {
      return '';
    }
    return ext;
  }

  private syncSpatialAudioState(): void {
    this.applySpatialAudioState(AudioEnhanceManager.getInstance().refreshState());
  }

  /** 空间音频标签显示条件：系统开关开启且当前输出设备支持（低延时无三方检测接口，不参与判定） */
  private applySpatialAudioState(state: AudioEnhanceState): void {
    this.spatialAudioOn = state.spatializationEnabled && state.spatializationSupported;
  }

  private syncLyricState(state: LyricState): void {
    this.lyricLoading = state.loading;
    this.lyrics = state.lyrics;
    this.hasTranslation = state.hasTranslation;
    this.hasRomanization = state.hasRomanization;
    this.lyricRawLrc = state.rawLrc;
    this.lyricTranslation = state.translation;
  }

  /** 进入歌词模式：定位到当前行 */
  private enterLyricMode(): void {
    this.setLyricMode(true);
  }

  /** 分段按钮选中回调：0=封面，1=歌词 */
  private onSegmentSelected(index: number): void {
    if (index === 0) {
      this.setLyricMode(false);
    } else {
      this.enterLyricMode();
    }
  }

  /** 切换封面/歌词模式（显式动画包裹挂载/卸载渐隐） */
  private setLyricMode(on: boolean): void {
    if (this.showLyric === on) {
      return;
    }
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, () => {
      this.showLyric = on;
    });
  }

  /** 打开弹窗并同步前景模糊 */
  private openDialogWithBlur(key: string): void {
    this.isForegroundBlur = true;
    DialogManager.onDialogClosed = (): void => {
      this.isForegroundBlur = false;
    };
    DialogManager.OpenDialog(key);
  }

  /** 歌词字体缩放系数 */
  private lyricFontScale(): number {
    const idx = this.lyricFontIndex;
    return idx >= 0 && idx < LYRIC_FONT_SCALES.length ? LYRIC_FONT_SCALES[idx] : 1;
  }

  /** 底部功能按钮列表（投播为系统 AVCastPicker，不在数据源内） */
  private bottomActionItems(): Array<BottomAction> {
    const items: Array<BottomAction> = [];
    items.push(new BottomAction(
      this.isFavorited ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'), '收藏',
      this.isFavorited ? '#E84026' : $r('sys.color.icon_secondary'),
      this.isFavorited ? '#E84026' : $r('sys.color.font_secondary'),
      (): void => { this.toggleFavorite(); },
      this.isFavorited ? '_on' : '_off'));
    items.push(new BottomAction($r('sys.symbol.square_and_arrow_down'), '下载',
      $r('sys.color.icon_secondary'), $r('sys.color.font_secondary'),
      (): void => { this.downloadCurrent(); }));
    items.push(new BottomAction($r('sys.symbol.message'), '评论',
      this.canComment() ? $r('sys.color.icon_secondary') : $r('sys.color.icon_tertiary'),
      this.canComment() ? $r('sys.color.font_secondary') : $r('sys.color.font_tertiary'),
      (): void => { this.openComments(); },
      this.canComment() ? '_on' : '_off'));
    items.push(new BottomAction($r('sys.symbol.waveform_headphones'), 'EQ',
      this.eqOn ? appState.accentColor : $r('sys.color.icon_secondary'),
      this.eqOn ? appState.accentColor : $r('sys.color.font_secondary'),
      (): void => { this.showEqSheet = true; },
      this.eqOn ? '_on' : '_off'));
    items.push(new BottomAction($r('sys.symbol.ellipsis_circle'), '更多',
      $r('sys.color.icon_secondary'), $r('sys.color.font_secondary'),
      (): void => { this.showMore = true; }));
    return items;
  }

  /** 歌词模式底部操作按钮列表 */
  private lyricActionItems(): Array<LyricAction> {    const items: Array<LyricAction> = [];
    items.push(new LyricAction($r('sys.symbol.clock'), '时间偏移', (): void => {
      this.showLyricOffsetMenu();
    }));
    items.push(new LyricAction($r('sys.symbol.textformat'), '字体大小', (): void => {
      this.showLyricFontMenu();
    }));
    items.push(new LyricAction($r('sys.symbol.magnifyingglass'), '搜索歌词', (): void => {
      this.searchLyricForCurrent();
    }));
    items.push(new LyricAction($r('sys.symbol.translate'), '翻译', (): void => {
      this.getUIContext().animateTo({ duration: 250, curve: Curve.Linear }, () => {
        this.toggleTranslation();
      });
    }, this.showTranslation));
    if (this.hasRomanization) {
      items.push(new LyricAction($r('sys.symbol.character_textbox'), '音译', (): void => {
        this.getUIContext().animateTo({ duration: 250, curve: Curve.Linear }, () => {
          this.toggleRomanization();
        });
      }, this.showRomanization));
    }
    items.push(new LyricAction($r('sys.symbol.text_bubble_left_2'), '悬浮歌词', (): void => {
      if (floatLyricManager.enabled) {
        floatLyricManager.close().catch((): void => {
        });
      } else {
        floatLyricManager.open().then((ok: boolean): void => {
          if (!ok) {
            this.showToast('画中画不可用，请检查系统设置');
          }
        });
      }
    }, floatLyricManager.enabled));
    items.push(new LyricAction($r('sys.symbol.ellipsis_circle'), '更多', (): void => {
      this.activeSheet = PlayerPage.SHEET_LYRIC_MORE;
      this.isSheetVisible = true;
    }));
    return items;
  }

  /** 歌词「更多」面板行列表 */
  private lyricMoreItems(): Array<LyricAction> {
    const items: Array<LyricAction> = [];
    items.push(new LyricAction($r('sys.symbol.square_and_arrow_down'), '下载歌词', (): void => {
      this.downloadLyric();
    }));
    items.push(new LyricAction($r('sys.symbol.doc_filled_on_doc'), '复制歌词', (): void => {
      this.copyLyric();
    }));
    items.push(new LyricAction($r('sys.symbol.square_and_pencil'), '编辑歌词', (): void => {
      this.openLyricEditor();
    }));
    return items;
  }

  /** 时间偏移：±5s 步进 0.5s 滚轮选择，确定后立即生效并重新解析 */
  private showLyricOffsetMenu(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    const options: Array<string> = [];
    for (let i = -10; i <= 10; i++) {
      const v = i / 2;
      options.push((v > 0 ? '+' : '') + v.toFixed(1) + 's');
    }
    const prop = MediaExtra.getMediaExtraProperty(current, 'lyricOffset');
    const offset = typeof prop === 'number' ? prop : 0;
    DialogManager.pickerTitle = '歌词时间偏移';
    DialogManager.pickerOptions = options;
    DialogManager.pickerIndex = Math.round(offset * 2) + 10;
    DialogManager.pickerConfirm = (index: number): void => {
      const newOffset = (index - 10) / 2;
      if (newOffset === offset) {
        return;
      }
      lyricManager.updateLyricOffset(current, newOffset);
      this.showToast(newOffset === 0 ? '已恢复默认偏移' :
        '歌词已偏移 ' + (newOffset > 0 ? '+' : '') + newOffset.toFixed(1) + 's');
    };
    this.openDialogWithBlur('选择器');
  }

  /** 字体大小：滚轮选择档位（小/标准/大/特大） */
  private showLyricFontMenu(): void {
    DialogManager.pickerTitle = '歌词字体大小';
    DialogManager.pickerOptions = LYRIC_FONT_LABELS;
    DialogManager.pickerIndex = this.lyricFontIndex;
    DialogManager.pickerConfirm = (index: number): void => {
      if (index === this.lyricFontIndex) {
        return;
      }
      this.lyricFontIndex = index;
      appConfig.setConfig(ConfigKeys.LYRIC_FONT_SIZE, index);
      this.showToast('字体大小：' + LYRIC_FONT_LABELS[index]);
    };
    this.openDialogWithBlur('选择器');
  }

  /** 翻译显示开关（持久化） */
  private toggleTranslation(): void {
    this.showTranslation = !this.showTranslation;
    appConfig.setConfig(ConfigKeys.LYRIC_SHOW_TRANSLATION, this.showTranslation);
    this.showToast(this.showTranslation ? '已显示翻译' : '已隐藏翻译');
  }

  /** 音译（罗马音）显示开关（持久化） */
  private toggleRomanization(): void {
    this.showRomanization = !this.showRomanization;
    appConfig.setConfig(ConfigKeys.LYRIC_SHOW_ROMANIZATION, this.showRomanization);
    this.showToast(this.showRomanization ? '已显示音译' : '已隐藏音译');
  }

  /** 搜索歌词：弹窗选择歌词音源插件，从该插件匹配歌词并刷新展示 */
  private searchLyricForCurrent(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    const plugins = LyricSearch.lyricSourcePlugins();
    if (plugins.length === 0) {
      this.showToast('无可用插件');
      return;
    }
    const names: Array<string> = [LyricSearch.AUTO_SOURCE];
    for (const p of plugins) {
      names.push(p.name);
    }
    DialogManager.SelectLyricSource(current, names, (pluginName: string, title: string, artist: string): void => {
      this.showToast('正在搜索歌词…');
      LyricSearch.searchLyric(current, pluginName, title, artist).then((lyric: LyricSource | null): void => {
        if (lyric !== null && !lyric.isEmpty()) {
          lyricManager.reloadLyric();
          this.showToast('歌词已更新');
        } else {
          this.showToast('未找到歌词');
        }
      }).catch((_e: Object): void => {
        this.showToast('歌词获取失败');
      });
    });
  }

  /** 复制歌词原文到剪贴板 */
  private copyLyric(): void {
    const text = this.lyricRawLrc;
    if (text.length === 0) {
      this.showToast('暂无歌词');
      return;
    }
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.showToast('已复制歌词');
    }).catch((_e: Object): void => {
      this.showToast('复制失败');
    });
  }

  /** 下载歌词：把当前歌词保存为音频同目录同名 .lrc 文件（sidecar），并清除关联歌词使其立即生效；
   *  本地音乐下次扫描导入同一音频文件时会自动匹配该歌词文件 */
  private downloadLyric(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    const localPath = MediaUtils.getLocalPath(current);
    if (localPath === null || localPath.length === 0 || localPath.startsWith('content://')) {
      this.showToast('仅支持本地/已下载歌曲');
      return;
    }
    const raw = this.lyricRawLrc;
    if (raw.length === 0) {
      this.showToast('暂无歌词');
      return;
    }
    const lastDot = localPath.lastIndexOf('.');
    const basePath = lastDot === -1 ? localPath : localPath.substring(0, lastDot);
    if (!FileUtils.writeFileText(basePath + '.lrc', raw)) {
      this.showToast('歌词下载失败');
      return;
    }
    // 翻译保存为同名 .tran.lrc；无翻译时清除旧翻译文件避免残留
    const trans = this.lyricTranslation;
    if (trans.length > 0) {
      FileUtils.writeFileText(basePath + '.tran.lrc', trans);
    } else {
      FileUtils.unlink(basePath + '.tran.lrc');
    }
    // 清除跨插件关联歌词，让本地歌词文件优先生效
    MediaExtra.removeMediaExtraProperty(current, 'associatedLrc');
    lyricManager.reloadLyric();
    this.showToast('歌词已下载');
  }

  /** 打开编辑歌词面板（预填当前歌词原文） */
  private openLyricEditor(): void {
    this.lyricEditText = this.lyricRawLrc;
    this.activeSheet = PlayerPage.SHEET_LYRIC_EDITOR;
    this.isSheetVisible = true;
  }

  /** 保存编辑的歌词：写入本地歌词并立即刷新 */
  private saveLyricEditor(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    const text = this.lyricEditText.trim();
    if (text.length === 0) {
      this.showToast('歌词内容不能为空');
      return;
    }
    lyricManager.uploadLocalLyric(current, text, 'raw').then((): void => {
      this.isSheetVisible = false;
      this.showToast('歌词已更新');
    });
  }

  private refreshFavorite(): void {
    const current = this.currentMusic;
    if (current === null) {
      this.isFavorited = false;
      return;
    }
    const favList = musicSheet.getMusicList(musicSheet.defaultSheet.id);
    for (const it of favList) {
      if (MediaUtils.isSameMediaItem(it, current)) {
        this.isFavorited = true;
        return;
      }
    }
    this.isFavorited = false;
  }

  private toggleFavorite(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    if (this.isFavorited) {
      musicSheet.removeMusic(musicSheet.defaultSheet.id, [current]).then((): void => {
        this.isFavorited = false;
        this.showToast('已取消收藏');
      });
    } else {
      musicSheet.addMusic(musicSheet.defaultSheet.id, current).then((): void => {
        this.isFavorited = true;
        this.showToast('已收藏到「我的收藏」');
      });
    }
  }

  /** 下载当前歌曲（本地/已下载音乐除外；已在下载列表中则提示） */
  private downloadCurrent(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    if (localMusicSheet.isLocalMusicExisting(current) !== null || downloadedSheet.isLocalMusicExisting(current) !== null) {
      this.showToast('本地音乐无需下载');
      return;
    }
    if (downloader.getDownloadTask(current) !== null) {
      this.showToast('已在下载列表中');
      return;
    }
    // 弹窗填写目标子文件夹（留空 = 默认下载目录），与歌曲操作面板一致
    DialogManager.downloadFolderValue = '';
    DialogManager.downloadFolderConfirm = (folder: string): void => {
      downloader.download(current, appConfig.getDefaultDownloadQuality(), folder);
      this.showToast('已加入下载队列');
    };
    this.openDialogWithBlur('下载到文件夹');
  }

  /** 当前歌曲的插件是否支持获取评论 */
  private canComment(): boolean {
    const current = this.currentMusic;
    if (current === null) {
      return false;
    }
    const plugin = pluginManager.getByMedia(current);
    return plugin !== null && plugin.hasMethod('getMusicComments');
  }

  private openComments(): void {
    if (!this.canComment()) {
      this.showToast('当前歌曲不支持评论');
      return;
    }
    this.comments = [];
    this.commentSource.reload(this.comments);
    this.commentsEnded = false;
    this.commentsLoading = true;
    this.commentsPage = 1;
    this.activeSheet = PlayerPage.SHEET_COMMENTS;
    this.isSheetVisible = true;
    this.loadComments(1);
  }

  private loadComments(page: number): void {
    const current = this.currentMusic;
    const plugin = current === null ? null : pluginManager.getByMedia(current);
    if (current === null || plugin === null) {
      this.commentsLoading = false;
      return;
    }
    this.commentsReqId += 1;
    const reqId = this.commentsReqId;
    plugin.methods.getMusicComments(current, page).then((result: CommentsResult): void => {
      if (reqId !== this.commentsReqId) {
        return;
      }
      if (page === 1) {
        this.comments = result.data;
      } else {
        this.comments = this.comments.concat(result.data);
      }
      this.commentSource.reload(this.comments);
      this.commentsEnded = result.isEnd;
      this.commentsPage = page;
      this.commentsLoading = false;
    }).catch((_e: Object): void => {
      if (reqId !== this.commentsReqId) {
        return;
      }
      this.commentsLoading = false;
      if (page === 1) {
        this.showToast('评论获取失败');
      }
    });
  }

  private loadMoreComments(): void {
    if (this.commentsLoading || this.commentsEnded) {
      return;
    }
    this.commentsLoading = true;
    this.loadComments(this.commentsPage + 1);
  }

  /** 音质选择：TextPicker 滚轮（当前档标注），确定生效，取消/关闭弹窗不更改 */
  private showQualityMenu(): void {
    const options: Array<string> = [];
    for (const q of QUALITY_KEYS) {
      options.push(PlayerPage.qualityLabel(q) + (q === trackPlayer.quality ? '（当前）' : ''));
    }
    DialogManager.pickerTitle = '切换音质';
    DialogManager.pickerOptions = options;
    DialogManager.pickerIndex = QUALITY_KEYS.indexOf(trackPlayer.quality);
    DialogManager.pickerConfirm = (index: number): void => {
      if (index < 0 || index >= QUALITY_KEYS.length) {
        return;
      }
      const quality = QUALITY_KEYS[index];
      if (quality === trackPlayer.quality) {
        return;
      }
      trackPlayer.changeQuality(quality).then((ok: boolean): void => {
        if (ok) {
          this.currentQuality = quality;
        }
        this.showToast(ok ? '已切换为' + PlayerPage.qualityLabel(quality) + '音质' : '音质切换失败');
      });
    };
    this.openDialogWithBlur('选择器');
  }

  /** 切换系统音效开关 */
  private toggleAudioEffect(): void {
    const next = !this.audioEffectOn;
    playerEngine.setAudioEffectEnabled(next);
    this.audioEffectOn = next;
    this.showToast(next ? '音效已开启' : '音效已关闭');
  }

  /** 切换循环模式 */
  private toggleRepeatMode(): void {
    trackPlayer.toggleRepeatMode();
    this.repeatMode = trackPlayer.repeatMode;
    this.showToast(this.repeatMode === MusicRepeatMode.SHUFFLE ? '随机播放' :
      (this.repeatMode === MusicRepeatMode.SINGLE ? '单曲循环' : '列表循环'));
  }

  private togglePlay(): void {
    if (this.isPlaying) {
      trackPlayer.pause().catch((): void => {
      });
    } else {
      trackPlayer.play().catch((): void => {
      });
    }
  }

  private skipToPrevious(): void {
    trackPlayer.skipToPrevious().catch((): void => {
    });
  }

  private skipToNext(): void {
    trackPlayer.skipToNext().catch((): void => {
    });
  }

  /** 分享：本地文件直接发文件；网络歌曲发带标记文本（接收端 MusicFreeOH 可导入/播放） */
  private shareCurrent(): void {
    const current = this.currentMusic;
    if (current === null) {
      return;
    }
    ShareUtils.shareMusic(current, (message: string): void => {
      this.showToast(message);
    });
  }

  /** 循环模式图标：随机 / 单曲循环 / 列表循环 */
  private repeatIcon(): Resource {
    if (this.repeatMode === MusicRepeatMode.SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    if (this.repeatMode === MusicRepeatMode.SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    return $r('sys.symbol.repeat');
  }

  /** 进度条最大值（时长未知时保持 1 避免除零） */
  private sliderMax(): number {
    return this.duration > 0 ? this.duration : 1;
  }

  private static qualityLabel(q: QualityKey): string {
    if (q === 'low') {
      return '低';
    }
    if (q === 'high') {
      return '高';
    }
    if (q === 'super') {
      return '超高';
    }
    return '标准';
  }

  /** 评论时间（兼容秒/毫秒两种时间戳；无效时返回空） */
  private static formatCommentTime(createAt: number): string {
    if (createAt <= 0) {
      return '';
    }
    const ms = createAt > 1000000000000 ? createAt : createAt * 1000;
    const d = new Date(ms);
    const y = d.getFullYear();
    const mo = d.getMonth() + 1;
    const day = d.getDate();
    return y.toString() + '-' + (mo < 10 ? '0' + mo.toString() : mo.toString()) + '-' +
      (day < 10 ? '0' + day.toString() : day.toString());
  }

  private showToast(message: string): void {
    showUiToast(this.getUIContext(), message);
  }

  /** 当前歌曲是否本地音乐/已下载（决定封面右下角是否显示「选择封面」入口） */
  private isLocalLibraryMusic(): boolean {
    const music = this.currentMusic;
    return music !== null &&
      (localMusicSheet.isLocalMusic(music) !== null || downloadedSheet.isLocalMusic(music) !== null);
  }

  /** 封面右下角「选择封面」（仅本地音乐/已下载）：弹窗候选封面点选后写回并刷新播放页 */
  private pickCoverForCurrentMusic(): void {
    const target = this.currentMusic;
    if (target === null) {
      return;
    }
    DialogManager.PickCover(target, (artwork: string): void => {
      if (artwork.length === 0) {
        return;
      }
      CoverSearch.applyArtwork(target, artwork);
      this.showToast('封面已更新');
    });
  }

  // ==================== 断点适配 ====================

  /** 分栏布局（PC/窗口侧边栏模式、横屏/矮窗口，或宽度 lg 的宽屏）：左侧封面+控制组件纵向堆叠，右侧歌词常驻，无需封面/歌词切换 */
  private useSplitLayout(): boolean {
    return useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth) ||
      isLandscapeBreakpoint(appState.WidthBp, appState.HeightBp) || appState.WidthBp >= 2;
  }

  /** 分栏控件尺寸缩放：随窗口可用高度连续缩放（约 420vp 最紧凑 0.72，约 680vp 以上完整 1），
   *  避免按断点离散切换导致窗口尺寸变化时组件尺寸瞬间跳变 */
  private uiScale(): number {
    const h = (appState.screenHeight > 0 ? appState.screenHeight : playerAnim.screenHeight) -
      appState.topRect - appState.bottomRect;
    if (h <= 0) {
      return 1;
    }
    return Math.max(0.72, Math.min(1, (h - 420) / 260));
  }

  /** 大屏（lg）限宽居中，避免内容被拉满全屏；其余断点不限 */
  private bodyMaxWidth(): number {
    return contentMaxWidthVp(appState.WidthBp);
  }

  /** 分栏布局时压缩纵向间距，保证各组件完整展示不叠加 */
  private compactGap(vp: number): number {
    return this.useSplitLayout() ? Math.round(vp / 2) : vp;
  }

  build() {
    Stack() {
      // 背景：封面 + 主题色蒙层（去掉实时 blur(80)，用高 opacity 蒙层替代）
      if (this.currentMusic !== null && this.currentMusic.artwork.length > 0) {
        Image(ArtworkCache.resolve(this.currentMusic.artwork))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .blur(80)
          .draggable(false)
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor($r('sys.color.background_secondary'))
          .opacity(0.8)
        }

        if (this.currentMusic === null) {
          // 空态
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.music_note_list'))
              .fontSize(48)
              .fontColor([$r('sys.color.icon_tertiary')])
            Text('还没有正在播放的歌曲')
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else if (this.useSplitLayout()) {
          this.SplitBody()
        } else {
          this.PortraitBody()
        }



        // 「更多」歌曲操作面板（复用搜索页组件，内部自带 bindSheet）
        if (this.currentMusic !== null) {
          MusicOptionsSheet({
            show: this.showMore,
            optionsItem: this.currentMusic,
            isGoalForegroundBlur: false,
            onClose: (): void => {
              this.showMore = false;
              this.isForegroundBlur = false
            },
            appear: (): void => {
              this.isForegroundBlur = true
            }
          })
        }

        // 均衡器半模态（零高度挂载点）
        EqualizerSheet({
          show: this.showEqSheet,
          onClose: (): void => {
            this.showEqSheet = false;
            this.isForegroundBlur = false
            this.eqOn = EqualizerManager.getInstance().enabled;
          },
          appear:  (): void => {
            this.isForegroundBlur = true
          }
        })

      }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_secondary'))
    .foregroundBlurStyle(this.isForegroundBlur ? BlurStyle.Thin : BlurStyle.NONE,
      { colorMode: ThemeColorMode.SYSTEM, adaptiveColor: AdaptiveColor.DEFAULT, scale: 0.3 })
    // 展开态下拉收起：跟手 → 松手半屏判定回弹/<unused>（distance 20 防误触）
    .gesture(
      PanGesture({ fingers: 1, direction: PanDirection.Vertical, distance: 20 })
        .onActionUpdate((event: GestureEvent): void => {
          PlayerExpandAnimController.updateDrag(event.offsetY);
        })
        .onActionEnd((): void => {
          PlayerExpandAnimController.endDrag();
        })
    )
    .bindSheet(this.isSheetVisible, this.ActiveSheetBuilder(), {
      systemMaterial: sheetImmersiveModifier(),
      scrollSizeMode: ScrollSizeMode.CONTINUOUS, detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true, preferType: sheetPreferType(),
      backgroundColor: $r('sys.color.background_secondary'),
      onWillDisappear: () => {
        this.isSheetVisible = false;
        this.activeSheet = PlayerPage.SHEET_NONE;
        this.isForegroundBlur = false;
      },
      onWillAppear: () => {
        if (this.activeSheet !== PlayerPage.SHEET_LYRIC_EDITOR) {
          this.isForegroundBlur = true;
        }
      }
    })
  }

  /** 竖屏布局（保持原样式）：顶部栏 + 封面/歌词 + 信息 + 当前行歌词 + 进度 + 控制 + 底部功能 */
  @Builder
  PortraitBody() {
    Column() {
      this.PlayerTopBar(true)
      if (!this.showLyric) {
        this.CoverArea()
      } else {
        this.LyricArea()
      }
      this.SongInfo(1)
      if (!this.showLyric) {
        this.CurrentLyricPreview()
      }
      this.ProgressArea(1)
      this.ControlsRow(1)
      // 封面模式：歌曲功能按钮；歌词模式：歌词操作按钮
      if (!this.showLyric) {
        Row(){
          this.BottomActions(1)
        }.transition(TransitionEffect.move(TransitionEdge.START).animation({ duration: 300., curve: Curve.EaseOut }))
      } else {
        Row(){
          this.LyricActions(1)
        }.transition(TransitionEffect.move(TransitionEdge.END).animation({ duration: 300., curve: Curve.EaseOut }))
      }
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: this.bodyMaxWidth() })
    .padding({
      left: 24,
      right: 24,
      top: appState.topRect + 8,
      bottom: appState.bottomRect + 20
    })
  }

  @Local isBottonExpand: boolean = false

  /** 分栏布局：左侧从上到下依次为封面 + 名称/副文本 + 进度条和时间 + 播控按钮排 + 其他功能按钮排，右侧歌词常驻滚动 */
  @Builder
  SplitBody() {
    Column() {
      this.PlayerTopBar(false)
      Row({ space: 36 }) {
        // 左右两列各占 50%：封面（自动缩小，杜绝与下方组件叠加）+ 信息 + 进度 + 播控 + 功能键
        Column() {
          this.SplitCoverSlot()
          this.SongInfo(this.uiScale())
          this.ProgressArea(this.uiScale())
          this.ControlsRow(this.uiScale())
        }
        .layoutWeight(1)
        .height('100%')

        // 右侧：歌词常驻滚动（当前行自动居中）+ 底部歌词操作按钮排（与左侧功能按钮排底部对齐）
        Column() {
          this.LyricArea()
        }
        .layoutWeight(1)
        .height('100%')
      }
      .width('100%')
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.dot_grid_1x2_circle'))
        .fontSize(Math.max(20, Math.round(24 * this.uiScale())))
        .fontColor([$r('sys.color.icon_secondary')])
        .padding(5)
        .position({ bottom: this.isBottonExpand ? 47 : 0, right: 0 })
        .onClick(()=>{
          this.getUIContext().animateTo({ duration: 250, curve: Curve.Smooth }, (): void => {
            this.isBottonExpand = !this.isBottonExpand
          });
        })

      if (this.isBottonExpand){
          Row({ space: 36 }){
            Row(){
              this.BottomActions(this.uiScale())
            }.layoutWeight(1).width('50%')

            Row(){
              this.LyricActions(this.uiScale())
            }.layoutWeight(1).width('50%')
          }.width('100%').transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation({ duration: 300., curve: Curve.EaseOut }))
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      left: 32,
      right: 32,
      top: useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth) ? 6 : appState.topRect + 4,
      bottom: useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth) ? 32 : appState.bottomRect
    })
  }

  /** 分栏封面位：占左侧剩余高度并保持正方形居中（上限 340），高度不足时自动缩小避免叠加 */
  @Builder
  SplitCoverSlot() {
    Column() {
      Stack(){
        if (this.currentMusic !== null && this.currentMusic.artwork.length > 0) {
          Image(ArtworkCache.resolve(this.currentMusic.artwork))
            .height('100%')
            .aspectRatio(1)
            .constraintSize({ maxWidth: 340 })
            .borderRadius(24)
            .objectFit(ImageFit.Cover)
            .shadow({
              radius: 80,
              color: $r('sys.color.slider_block_shadow_color'),
              offsetX: 0,
              offsetY: 0
            })
            .draggable(false)
            .id('player_page_cover')
            .opacity(playerAnim.bigCoverHidden ? 0 : 1)
        } else {
          Column() {
            SymbolGlyph($r('sys.symbol.music'))
              .fontSize(64)
              .fontColor([$r('sys.color.icon_secondary')])
          }
          .height('100%')
          .aspectRatio(1)
          .constraintSize({ maxHeight: 340 })
          .borderRadius(24)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .id('player_page_cover')
          .opacity(playerAnim.bigCoverHidden ? 0 : 1)
          .shadow({
            radius: 80,
            color: $r('sys.color.slider_block_shadow_color'),
            offsetX: 0,
            offsetY: 0
          })
        }
        // 封面右下角「选择封面」入口（仅本地音乐/已下载歌曲显示）
        this.SearchCoverButton({ x: '2%', y: '2%' })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .margin({ top: 4, bottom: 4 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 顶部栏：收起 + 封面/歌词切换（居中，宽屏分栏时常驻歌词无需切换） + 分享 */
  @Builder
  PlayerTopBar(showToggle: boolean) {
    Row() {
      Row() {
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(26)
          .fontColor([$r('sys.color.icon_primary')])
          .onClick(() => {
            // 一镜到底收起回迷你条
            PlayerExpandAnimController.collapse();
          })
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)

      // 封面 | 歌词 分段切换（宽屏分栏下歌词常驻，隐藏切换）
      if (showToggle) {
        Stack({ alignContent: Alignment.Start }){
          Row()
            .width('50%')
            .height(26)
            .borderRadius(13)
            .backgroundColor($r('sys.color.background_secondary'))
            .opacity(0.7)
            // 位移必须用绝对值：'50%' 与 0 之间无法插值，animateTo 会瞬移；49 = 滑轨内宽 98 的一半
            .offset({ x: this.showLyric ? 49 : 0 })

          Row({ space: 2 }) {
            ForEach(['封面', '歌词'],(v: ResourceStr, i: number)=>{
              Text(v)
                .fontSize(12)
                .fontWeight(this.currIndex === i ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.currIndex === i  ? appState.accentColor : $r('sys.color.font_tertiary'))
                .height(26)
                .layoutWeight(1)
                .textAlign(TextAlign.Center)
                .onClick(() => {
                  this.currIndex = i
                  this.onSegmentSelected(i)
                })
            })
          }
          .width('100%')
        }
        .width(104)
        .height(30)
        .borderRadius(15)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .padding(3)
      }

      Row() {
        SymbolGlyph($r('sys.symbol.share'))
          .fontSize(20)
          .fontColor([$r('sys.color.icon_primary')])
          .onClick(() => {
            this.shareCurrent();
          })
      }
      .layoutWeight(1)
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
      .padding({ right: useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth) ? '11.5%' : 0 })
    }
    .width('100%')
    .height(32)
    .opacity(playerAnim.topBarOpacity)
    .padding({ bottom: this.useSplitLayout() ? 4 : 16 })
  }

  private panOptionL: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Left, distance: 50 })
  private panOptionR: PanGestureOptions = new PanGestureOptions({ direction: PanDirection.Right, distance: 50 })

  /** 封面区（竖屏专用：点击/左滑进入歌词模式，撑满剩余高度） */
  @Builder
  CoverArea() {
    Stack(){
      // 封面（点击/左滑进入歌词模式）
      Column() {
        Stack(){
          if (this.currentMusic !== null && this.currentMusic.artwork.length > 0) {
            Image(ArtworkCache.resolve(this.currentMusic.artwork))
              .width(280)
              .aspectRatio(1)
              //.sourceSize({ width: 280, height: 280 })会造成封面变形
              .borderRadius(24)
              .objectFit(ImageFit.Cover)
              .shadow({
                radius: 80,
                color: $r('sys.color.slider_block_shadow_color'),
                offsetX: 0,
                offsetY: 0
              })
              .id('player_page_cover')
              .opacity(playerAnim.bigCoverHidden ? 0 : 1)
              .draggable(false)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.music'))
                .fontSize(64)
                .fontColor([$r('sys.color.icon_secondary')])
            }
            .width(280)
            .height(280)
            .borderRadius(24)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .id('player_page_cover')
            .opacity(playerAnim.bigCoverHidden ? 0 : 1)
            .shadow({
              radius: 80,
              color: $r('sys.color.slider_block_shadow_color'),
              offsetX: 0,
              offsetY: 0
            })
          }

          // 封面右下角「选择封面」入口（仅本地音乐/已下载歌曲显示）
          this.SearchCoverButton({ x: '2%', y: '2%' })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.currIndex = 1
        this.enterLyricMode();
      })
      .gesture(
        PanGesture(this.panOptionL)
          .onActionStart((event: GestureEvent) => {
            if(event){
              this.currIndex = 1
              this.enterLyricMode();
            }
          })
      )
    }.layoutWeight(1)
    .transition(TransitionEffect.OPACITY)
  }

  /**
   * 搜索封面按钮
   */
  @Builder
  SearchCoverButton(offset: Position | Edges | LocalizedEdges) {
    // 封面右下角「选择封面」入口（仅本地音乐/已下载歌曲显示）
    Row() {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(18)
        .fontColor([Color.White])
        .fontWeight(FontWeight.Bold)
    }
    .backdropBlur(10)
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .width(36)
    .height(36)
    .scale(!this.isBottonExpand ? { x: 1, y: 1 } : { x: 0.85, y: 0.85 })
    .borderRadius(18)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .shadow({ radius: 12, color: 'rgba(0,0,0,0.35)', offsetX: 0, offsetY: 4 })
    .offset(offset)
    .opacity(playerAnim.bigCoverHidden ? 0 : 1)
    .onClick(() => {
      this.pickCoverForCurrentMusic();
    })
    .layoutGravity(LocalizedAlignment.BOTTOM_END)// stack组件中子组件对齐位置
  }

  /** 歌词区（横向滑动返回封面） */
  @Builder
  LyricArea() {
    // 歌词区：横向滑动返回封面
    Column() {
      if (this.lyricLoading) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color($r('sys.color.icon_tertiary'))
          Text('歌词加载中…')
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.lyrics.length === 0) {
        Column() {
          Text('暂无歌词')
            .fontSize(14)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        LyricView({
          lyrics: this.lyrics,
          positionProvider: (): number => trackPlayer.getProgress().position,
          isPlaying: this.isPlaying,
          fontScale: this.lyricFontScale(),
          highlightColor: appState.accentColor,
          showTranslation: this.showTranslation,
          hasTranslation: this.hasTranslation,
          showRomanization: this.showRomanization,
          hasRomanization: this.hasRomanization,
          lyricOffset: lyricManager.offset,
          lyricAlignment: this.lyricAlignment,
          onSeek: (time: number): void => {
            trackPlayer.seekTo(time);
          },
          onLyricLineChange: (item: ParsedLrcItem | null): void => {
            this.currentLyric = item;
          }
        })
      }
    }
    .width('100%')
    .layoutWeight(1)
    //右滑滑手势
    .gesture(
      PanGesture(this.panOptionR)
        .onActionStart((event: GestureEvent) => {
          if(event){
            this.currIndex = 0
            this.setLyricMode(false);
          }
        }),
    )
    .transition(TransitionEffect.OPACITY)
  }

  /** 歌曲信息（s：分栏缩放系数，竖屏传 1 保持原样式） */
  @Builder
  SongInfo(s: number) {
    // 歌曲信息
    if (this.currentMusic !== null) {
      Column({ space: Math.max(4, Math.round(6 * s)) }) {
        Row({ space: 3 }) {
          Text(this.currentMusic.title)
            .fontSize(Math.max(18, Math.round(22 * s)))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .layoutWeight(1)
            .textOverflow({ overflow: TextOverflow.MARQUEE })
          if (this.spatialAudioOn) {
            Text('空间音频')
              .fontSize(11)
              .fontColor(Color.White)
              .padding(5)
              .borderRadius(3)
              .backgroundColor('#ffffaa00')
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.currentMusic.artist +
          (this.currentMusic.album.length > 0 ? ' · ' + this.currentMusic.album : ''))
          .fontSize(Math.max(12, Math.round(13 * s)))
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: this.compactGap(20) })
    }
  }

  /** 当前行歌词（仅封面模式显示；横屏分栏空间紧凑不展示） */
  @Builder
  CurrentLyricPreview() {
    Column({ space: 3 }) {
      if (this.lyricLoading) {
        Text('歌词加载中…')
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else if (this.currentLyric === null) {
        Text('暂无歌词')
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else {
        Text(this.currentLyric.lrc)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.currentLyric.translation.length > 0) {
          Text(this.currentLyric.translation)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
    }
    .width('100%')
    .height(42)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .margin({ top: this.compactGap(10) })
    .transition(TransitionEffect.OPACITY)
  }

  /** 进度条（s：分栏缩放系数，竖屏传 1 保持原样式） */
  @Builder
  ProgressArea(s: number) {
    // 进度条
    Column() {
      Slider({
        value: Math.min(this.currentPosition, this.sliderMax()),
        min: 0,
        max: this.sliderMax(),
        style: SliderStyle.NONE
      })
        .height(Math.max(15, Math.round(20 * s)))
        .selectedColor($r('sys.color.icon'))
        .trackColor($r('sys.color.comp_background_tertiary'))
        .blockColor($r('sys.color.icon'))
        .trackThickness(this.isSeeking ? 8 : 5)
        .width('100%')
        .attributeModifier(sliderImmersiveModifier)
        .onChange((value: number, mode: SliderChangeMode) => {
          this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
            // Slider 在 value/max 动画不同步时可能越界回调负数，统一钳位到 [0, sliderMax]
            const v = value > 0 ? Math.min(value, this.sliderMax()) : 0;
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.isSeeking = true;
              this.currentPosition = v;
            } else {
              // End（拖动结束）/ Click（点按）：提交进度
              this.isSeeking = false;
              this.currentPosition = v;
              trackPlayer.seekTo(v);
            }
          });
        })
      Row() {
        Text(formatDuration(this.currentPosition))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
        // 音质入口（时间行中间：纯文本，无图标、无下方文本；音质 + 音频格式）
        Text(){
          Span(PlayerPage.qualityLabel(this.currentQuality))
          Span(' ')
          if (this.currentFormat.length > 0) {
            Span(this.currentFormat)
          }
        }
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .borderRadius(5)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .onClick(() => {
            this.showQualityMenu();
          })
        Text(this.duration > 0 ? formatDuration(this.duration) : '--:--')
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)
      .margin({ top: 2 })
    }
    .width('100%')
    .margin({ top: this.compactGap(3), bottom: this.compactGap(3) })
  }

  /** 播放控制：循环模式 | 上一首 | 播放/暂停 | 下一首 | 播放队列（s：分栏缩放系数，竖屏传 1 保持原样式） */
  @Builder
  ControlsRow(s: number) {
    // 播放控制：循环模式 | 上一首 | 播放/暂停 | 下一首 | 播放队列
    Row() {
      SymbolGlyph(this.repeatIcon())
        .fontSize(Math.max(20, Math.round(24 * s)))
        .fontColor([$r('sys.color.icon_secondary')])
        .padding(Math.max(2, Math.round(4 * s)))
        .onClick(() => {
          this.toggleRepeatMode();
        })

      SymbolGlyph($r('sys.symbol.backward_end_fill'))
        .fontSize(Math.max(26, Math.round(36 * s)))
        .fontColor([$r('sys.color.icon_primary')])
        .padding(Math.max(2, Math.round(8 * s)))
        .onClick(() => {
          this.skipToPrevious();
        })

      if (this.sourceLoading) {
        // 切歌拉源中：播放键转圈
        CommonLoading({ sizeValue: Math.max(42, Math.round(58 * s)), loadColor: $r('sys.color.icon_primary') })
      } else {
        SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause_circle_fill') : $r('sys.symbol.play_circle_fill'))
          .fontSize(Math.max(42, Math.round(58 * s)))
          .fontColor([$r('sys.color.icon_primary')])
          .onClick(() => {
            this.togglePlay();
          })
      }

      SymbolGlyph($r('sys.symbol.forward_end_fill'))
        .fontSize(Math.max(26, Math.round(36 * s)))
        .fontColor([$r('sys.color.icon_primary')])
        .padding(Math.max(2, Math.round(8 * s)))
        .onClick(() => {
          this.skipToNext();
        })

      SymbolGlyph($r('sys.symbol.music_note_list'))
        .fontSize(Math.max(20, Math.round(24 * s)))
        .fontColor([$r('sys.color.icon_secondary')])
        .padding(Math.max(2, Math.round(4 * s)))
        .onClick(() => {
          this.activeSheet = PlayerPage.SHEET_QUEUE;
          this.isSheetVisible = true;
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8 })
    .margin({ top: this.compactGap(16) })
  }

  /** 底部功能：投播 / 收藏 / 下载 / 评论 / EQ / 更多（s：分栏缩放系数，竖屏传 1 保持原样式） */
  @Builder
  BottomActions(s: number) {
    // 底部功能：投播 / 收藏 / 下载 / 评论 / EQ / 更多
    Row() {
      // 投播：系统 AVCastPicker 组件（点击拉起设备选择面板）
      Column({ space: Math.max(3, Math.round(5 * s)) }) {
        AVCastPicker({
          customPicker: (): void => {
            this.CastPickerIcon(s);
          },
          onStateChange: (state: AVCastPickerState) => {
            if(state === AVCastPickerState.STATE_APPEARING){
              this.isForegroundBlur = true
            }else{
              this.isForegroundBlur = false
            }
          }
        })
          .width(Math.max(20, Math.round(24 * s)))
          .height(Math.max(20, Math.round(24 * s)))
        Text('投播')
          .fontSize(Math.max(9, Math.round(10 * s)))
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Center)

      ForEach(this.bottomActionItems(), (item: BottomAction) => {
        Column({ space: Math.max(3, Math.round(5 * s)) }) {
          SymbolGlyph(item.icon)
            .fontSize(Math.max(20, Math.round(24 * s)))
            .fontColor([item.iconColor])
          Text(item.label)
            .fontSize(Math.max(9, Math.round(10 * s)))
            .fontColor(item.textColor)
        }
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          item.onTap();
        })
      }, (item: BottomAction) => item.label + item.stateKey)
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
    .margin({ top: this.compactGap(25) })
  }

  /** 歌词模式底部操作：时间偏移 / 字体大小 / 搜索歌词 / 翻译 / 悬浮歌词 / 更多（s：分栏缩放系数，样式同 BottomActions） */
  @Builder
  LyricActions(s: number) {
    Row() {
      ForEach(this.lyricActionItems(), (item: LyricAction) => {
        Column({ space: Math.max(3, Math.round(5 * s)) }) {
          SymbolGlyph(item.icon)
            .fontSize(Math.max(20, Math.round(24 * s)))
            .fontColor([item.highlight ?
              appState.accentColor : $r('sys.color.icon_secondary')])
          Text(item.label)
            .fontSize(Math.max(9, Math.round(10 * s)))
            .fontColor(item.highlight ?
              appState.accentColor : $r('sys.color.font_secondary'))
        }
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          item.onTap();
        })
      }, (item: LyricAction) => item.label + (item.highlight ? '_on' : '_off'))
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
    .margin({ top: this.compactGap(25) })
  }

  /** 歌词对齐菜单项（当前选中项带勾选图标） */
  private lyricAlignEntries(): Array<MenuOptionEntry> {
    const entries: Array<MenuOptionEntry> = [
      new MenuOptionEntry('left', '左对齐', this.lyricAlignment === 'left'),
      new MenuOptionEntry('center', '中间对齐', this.lyricAlignment === 'center'),
      new MenuOptionEntry('right', '右对齐', this.lyricAlignment === 'right')
    ];
    return entries;
  }

  /** 歌词对齐菜单 */
  @Builder
  private lyricAlignMenu(): void {
    OptionsMenuBuilder(this.lyricAlignEntries(), (value: string): void => {
      // 先收起菜单再改对齐状态：避免状态刷新时 bindMenu 的 isShow 仍为 true 导致菜单再次弹出
      this.showLyricAlignMenu = false;
      this.applyLyricAlignment(value);
    })
  }

  /** 应用歌词对齐方式并持久化 */
  private applyLyricAlignment(value: string): void {
    this.lyricAlignment = value;
    appConfig.setConfig(ConfigKeys.LYRIC_ALIGNMENT, value);
  }

  /** 当前歌词对齐方式文案 */
  private lyricAlignLabel(): string {
    if (this.lyricAlignment === 'left') {
      return '左对齐';
    }
    if (this.lyricAlignment === 'right') {
      return '右对齐';
    }
    return '中间对齐';
  }

  /** 歌词「更多」半模态：复制歌词 / 编辑歌词 / 歌词对齐 / 悬浮歌词设置 */
  @Builder
  LyricMoreSheetBuilder() {
    Column() {
      Text('歌词操作')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .margin({ bottom: 20 })
      List({ space: 12 }) {
        ForEach(this.lyricMoreItems(), (item: LyricAction) => {
          ListItem() {
            Row({ space: 12 }) {
              SymbolGlyph(item.icon)
                .fontSize(20)
                .fontColor([$r('sys.color.icon_secondary')])
              Text(item.label)
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
              Blank()
            }
            .width('100%')
            .height(48)
            .onClick(() => {
              item.onTap();
            })
          }.ListItemStyle()
        }, (item: LyricAction) => item.label)

        // 歌词对齐：右侧菜单（左对齐 / 中间对齐 / 右对齐，选中项带勾选）
        ListItem() {
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.line_3_horizontal'))
              .fontSize(20)
              .fontColor([$r('sys.color.icon_secondary')])
            Text('歌词对齐')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Text(this.lyricAlignLabel())
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(14)
              .fontColor([$r('sys.color.icon_tertiary')])
          }
          .width('100%')
          .height(48)
          .onClick(() => {
            this.showLyricAlignMenu = true;
          })
          .bindMenu(this.showLyricAlignMenu, this.lyricAlignMenu, {
            placement: Placement.BottomRight,
            onDisappear: (): void => {
              this.showLyricAlignMenu = false;
            }
          })
        }.ListItemStyle()

        // 桌面歌词开关
        ListItem() {
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.text_bubble_left_2'))
              .fontSize(20)
              .fontColor([$r('sys.color.icon_secondary')])
            Text('桌面歌词')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: floatLyricManager.enabled })
              .selectedColor(appState.accentColor)
              .onChange((isOn: boolean) => {
                if (isOn) {
                  floatLyricManager.open().then((ok: boolean): void => {
                    if (!ok) {
                      this.showToast('桌面歌词不可用，请检查系统设置');
                    }
                  });
                } else {
                  floatLyricManager.close().catch((): void => {
                  });
                }
              })
          }
          .width('100%')
          .height(48)
        }.ListItemStyle()

        // 提示
        ListItem() {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.info_circle'))
              .fontSize(16)
              .fontColor([$r('sys.color.icon_tertiary')])
            Text('字体颜色、背景等样式请在系统桌面歌词设置中调整')
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ top: 4, bottom: 4 })
        }.ListItemStyle()

        // 桌面歌词锁定开关（仅桌面歌词开启时显示）
        if (floatLyricManager.enabled)
          ListItem() {
            Row({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.lock'))
                .fontSize(20)
                .fontColor([$r('sys.color.icon_secondary')])
              Text('锁定桌面歌词')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: floatLyricManager.locked })
                .selectedColor(appState.accentColor)
                .onChange((isOn: boolean) => {
                  floatLyricManager.toggleLocked(isOn).catch((): void => {
                  });
                })
            }
            .width('100%')
            .height(48)
          }.ListItemStyle()
      }
      .width('100%')
      .scrollBar(BarState.Off)
     // .margin({ top: 16 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 12 + sheetTopAvoidVp(), bottom: 32 })
    .alignItems(HorizontalAlign.Start)
  }

  /** 编辑歌词半模态：多行编辑 + 保存/取消 */
  @Builder
  LyricEditorSheetBuilder() {
    Column() {
      Text('编辑歌词')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .margin({ bottom: 20 })
      TextArea({ text: this.lyricEditText, placeholder: '输入 LRC 歌词文本' })
        .width('100%')
        .constraintSize({ minHeight: 200, maxHeight: 320 })
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .alignSelf(ItemAlign.Start)
        .onChange((v: string): void => {
          this.lyricEditText = v;
        })
      Row({ space: 12 }) {
        ForEach(['取消', '保存'], (v: ResourceStr, i: number)=>{
          Button(v)
            .layoutWeight(1)
            .height(40)
            .fontSize(15)
            .backgroundColor(i === 0 ? $r('sys.color.comp_background_tertiary') : appState.accentColor)
            .fontColor(i === 0 ? $r('sys.color.font_primary') : undefined)
            .onClick(() => {
              if (i === 0) {
                this.activeSheet = PlayerPage.SHEET_LYRIC_MORE
              }else{
                this.saveLyricEditor();
              }
            })
        })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 12 + sheetTopAvoidVp(), bottom: 32 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  QueueSheetBuilder() {
    QueueSheet()
  }

  /** 当前激活的半模态面板：依据 activeSheet 枚举分发到对应 builder */
  @Builder
  ActiveSheetBuilder() {
    if (this.activeSheet === PlayerPage.SHEET_COMMENTS) {
      this.CommentsSheetBuilder()
    } else if (this.activeSheet === PlayerPage.SHEET_LYRIC_MORE) {
      this.LyricMoreSheetBuilder()
    } else if (this.activeSheet === PlayerPage.SHEET_LYRIC_EDITOR) {
      this.LyricEditorSheetBuilder()
    } else if (this.activeSheet === PlayerPage.SHEET_QUEUE) {
      this.QueueSheetBuilder()
    }
  }

  /** 投播组件自定义图标（s：分栏缩放系数，与其他功能按钮图标保持一致） */
  @Builder
  CastPickerIcon(s: number) {
    SymbolGlyph($r('sys.symbol.airplayaudio'))
      .fontSize(Math.max(20, Math.round(24 * s)))
      .fontColor([$r('sys.color.icon_secondary')])
  }

  /** 评论面板：列表分页加载，触底续拉 */
  @Builder
  CommentsSheetBuilder() {
    Column() {
      Text('评论')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
        .margin({ top: 4, bottom: 4 })

      if (this.commentsLoading && this.comments.length === 0) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color($r('sys.color.icon_tertiary'))
          Text('评论加载中…')
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.comments.length === 0) {
        Column() {
          Text('暂无评论')
            .fontSize(14)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        List() {
          LazyForEach(this.commentSource, (item: CommentItem) => {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 10 }) {
                  if (item.avatar.length > 0) {
                    Image(item.avatar)
                      .width(36)
                      .height(36)
                      .borderRadius(18)
                      .objectFit(ImageFit.Cover)
                      .alt($r('app.media.altImage'))
                      .draggable(false)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.person'))
                        .fontSize(18)
                        .fontColor([$r('sys.color.icon_secondary')])
                    }
                    .width(36)
                    .height(36)
                    .borderRadius(18)
                    .backgroundColor($r('sys.color.comp_background_tertiary'))
                    .justifyContent(FlexAlign.Center)
                    .alignItems(HorizontalAlign.Center)
                  }
                  Column({ space: 2 }) {
                    Text(item.nickName.length > 0 ? item.nickName : '匿名用户')
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text((item.location.length > 0 ? item.location + ' · ' : '') +
                      PlayerPage.formatCommentTime(item.createAt))
                      .fontSize(11)
                      .fontColor($r('sys.color.font_tertiary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Row({ space: 3 }) {
                    SymbolGlyph($r('sys.symbol.heart'))
                      .fontSize(13)
                      .fontColor([$r('sys.color.icon_tertiary')])
                    if (item.likeCount > 0) {
                      Text(item.likeCount.toString())
                        .fontSize(11)
                        .fontColor($r('sys.color.font_tertiary'))
                    }
                  }
                  .alignItems(VerticalAlign.Center)
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)

                Text(item.comment)
                  .fontSize(14)
                  .fontColor($r('sys.color.font_primary'))
                  .lineHeight(20)
                  .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ top: 12, bottom: 12 })
            }
          }, (item: CommentItem, index: number) => item.id + '_' + index.toString())

          if (!this.commentsEnded) {
            ListItem() {
              Column() {
                if (this.commentsLoading) {
                  LoadingProgress()
                    .width(22)
                    .height(22)
                    .color($r('sys.color.icon_tertiary'))
                } else {
                  Text('上拉加载更多')
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                }
              }
              .width('100%')
              .height(48)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .divider({
          strokeWidth: 0.5,
          color: $r('sys.color.comp_divider'),
          startMargin: 0,
          endMargin: 0
        })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onReachEnd(() => {
          this.loadMoreComments();
        })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 12 + sheetTopAvoidVp(), bottom: 24 })
  }
}

@Extend(ListItem)
function ListItemStyle() {
  .width('100%')
  .borderRadius(16)
  .padding(12)
  .backgroundColor($r('sys.color.comp_background_list_card'))
}