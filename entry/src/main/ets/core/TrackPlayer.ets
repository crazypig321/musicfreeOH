import { EventEmitter, EventListenerFn } from '../common/EventBus';
import { JsonUtil, JsonRecord } from '../utils/JsonUtil';
import { MusicRepeatMode, MAX_PLAYLIST_SIZE, LOCAL_PLUGIN_PLATFORM, CacheControl } from '../common/Consts';
import { MusicItem, MediaSource, QualityKey } from '../common/model/MediaTypes';
import { MediaUtils } from '../utils/MediaUtils';
import { MediaIndexMap } from '../utils/MediaIndexMap';
import { Qualities } from '../utils/Qualities';
import { SimilarMatch, SimilarPick } from '../utils/SimilarMatch';
import { Delay } from '../utils/Delay';
import { Log } from '../utils/Log';
import { BackgroundTask } from '../utils/BackgroundTask';
import { FileUtils } from '../utils/FileUtils';
import { PersistStatus } from './PersistStatus';
import { MediaCache } from './MediaCache';
import { appConfig } from './AppConfig';
import { musicHistory } from './MusicHistory';
import { localMusicSheet, downloadedSheet } from './LocalMusicSheet';
import { MediaExtra, MediaExtraProperties } from './MediaExtra';
import { pluginManager } from '../plugin/PluginManager';
import { Plugin } from '../plugin/Plugin';
import { SupportMediaType, SearchResult } from '../common/model/SheetTypes';
import { Network } from '../infra/Network';
import { playerEngine, PlayState } from './PlayerEngine';
import { audioCacheProxy } from './AudioCacheProxy';

/** 播放失败原因 */
export class PlayFailReason {
  static readonly FORBID_CELLUAR_NETWORK_PLAY = 'FORBID_CELLUAR_NETWORK_PLAY';
  static readonly PLAY_LIST_IS_EMPTY = 'PLAY_LIST_IS_EMPTY';
  static readonly INVALID_SOURCE = 'INVALID_SOURCE';
}

/** 播放进度（秒） */
export class ProgressInfo {
  position: number = 0;
  duration: number = 0;
}

/** 播放结束事件 */
export class PlayEndEvent {
}

/** 当前歌曲变化事件 */
export class CurrentMusicChangedEvent {
  music: MusicItem | null = null;
}

/** 进度变化事件 */
export class ProgressChangedEvent {
  position: number = 0;
  duration: number = 0;
}

/** 播放器状态变化事件 */
export class PlayStateChangedEvent {
  state: PlayState = PlayState.Idle;
}

/** 播放列表变化事件 */
export class PlayListChangedEvent {
}

/** 循环模式（播放方式）变化事件：播放页/播放队列 sheet 按钮同步用 */
export class RepeatModeChangedEvent {
  mode: MusicRepeatMode = MusicRepeatMode.QUEUE;
}

/** 播放音质变化事件：播放页音质入口文案同步用 */
export class QualityChangedEvent {
  quality: QualityKey = 'standard';
}

/** 音源加载完成事件（实际播放地址已切换到引擎） */
export class TrackSourceLoadedEvent {
  url: string = '';
}

/** 切歌拉源中状态变化事件（UI 播放键转圈用） */
export class SourceLoadingChangedEvent {
  loading: boolean = false;
}

/** 移动网络播放被禁止事件（UI 弹提示用） */
export class CellularForbiddenEvent {
}

/**
 * 播放器（移植自 trackPlayer/index.ts）
 * 底层由 PlayerEngine（avPlayer）承担，替代 react-native-track-player
 */
export class TrackPlayer {
  private static readonly HALF_MAX_PLAYLIST_SIZE = 5000;
  /** 播放中进度落盘节流间隔（ms） */
  private static readonly PROGRESS_PERSIST_INTERVAL_MS = 10000;
  private ee: EventEmitter = new EventEmitter();

  private currentMusicItem: MusicItem | null = null;
  private repeatModeValue: MusicRepeatMode = MusicRepeatMode.QUEUE;
  private qualityValue: QualityKey = 'standard';
  private playListItems: Array<MusicItem> = [];
  private currentIndex: number = -1;
  private playListIndexMap: MediaIndexMap = new MediaIndexMap();
  private serviceInited: boolean = false;
  /** 恢复期标记（对应 RN track.isInit，播放失败时不跳下一首） */
  private initRestoring: boolean = false;
  /** 已加载到引擎的源（对应 RNTP queue[0] 的 track） */
  private loadedMusic: MusicItem | null = null;
  /** 切歌拉源中（UI 播放键转圈用） */
  private sourceLoadingInternal: boolean = false;
  /** 预拉源序号：切歌后丢弃过期的预拉任务 */
  private prefetchSeq: number = 0;
  /** 防止连续播放失败时重复跳曲 */
  private handlingPlayFail: boolean = false;
  private progressTimer: number = -1;
  /** 上次进度落盘时间（节流用） */
  private lastProgressPersistAt: number = 0;
  /** 当前曲目待结算的真实收听秒数（500ms tick 按播放状态累计） */
  private pendingListenSeconds: number = 0;
  /** 正在累计收听时长的曲目（切歌时结算上一首） */
  private listenDurationItem: MusicItem | null = null;
  /** 接续（车机流转）目标端冷启动标记：恢复完成后无视「启动自动续播」设置直接续播 */
  private continuationPlaying: boolean = false;
  /** 冷启动恢复链（setupTrackPlayer 内拉源/seek/续播完成才算落定） */
  private restoreChain: Promise<void> = Promise.resolve();
  /** 播放代数：每次发起播放/切歌/换源/清队列时递增，跨 await 的异步链路凭代数丢弃过期请求 */
  private playRevision: number = 0;
  /** 音源加载串行链：所有引擎加载排队执行，防止两条 load 并发在同一 AVPlayer 上互相 reset */
  private sourceLoadChain: Promise<void> = Promise.resolve();

  constructor() {
  }

  // ---------------- 状态 ----------------

  get currentMusic(): MusicItem | null {
    return this.currentMusicItem;
  }

  /** 切歌拉源中（播放键转圈用） */
  get sourceLoading(): boolean {
    return this.sourceLoadingInternal;
  }

  get previousMusic(): MusicItem | null {
    const currentMusic = this.currentMusicItem;
    if (currentMusic === null) {
      return null;
    }
    return this.getPlayListMusicAt(this.currentIndex - 1);
  }

  get nextMusic(): MusicItem | null {
    const currentMusic = this.currentMusicItem;
    if (currentMusic === null) {
      return null;
    }
    return this.getPlayListMusicAt(this.currentIndex + 1);
  }

  get repeatMode(): MusicRepeatMode {
    return this.repeatModeValue;
  }

  get quality(): QualityKey {
    return this.qualityValue;
  }

  get playList(): Array<MusicItem> {
    return this.playListItems;
  }

  get playState(): PlayState {
    return playerEngine.state;
  }

  // ---------------- 初始化 ----------------

  setupTrackPlayer(): Promise<void> {
    const rate = PersistStatus.getRate();
    this.repeatModeValue = PersistStatus.getRepeatMode();
    // 播放页等常驻组件在 aboutToAppear 时读到的还是默认值，恢复后需广播同步
    const modeEv = new RepeatModeChangedEvent();
    modeEv.mode = this.repeatModeValue;
    this.ee.emit('repeat-mode-changed', modeEv);
    // 音质同理：恢复持久化音质并广播（冷启动时 qualityValue 仍是默认值）
    this.setQualityInternal(PersistStatus.getQuality());
    if (rate !== 1) {
      playerEngine.setRate(rate);
    }

    const musicQueue = PersistStatus.getPlayList();
    if (musicQueue.length > 0) {
      // 跨设备接续冷启动：源设备路径本机无效时重定向到本机文件
      musicQueue.forEach((it: MusicItem): void => {
        TrackPlayer.remapToLocalLibrary(it);
      });
      this.addAll(musicQueue, undefined, this.repeatModeValue === MusicRepeatMode.SHUFFLE);
    }

    const track = PersistStatus.getMusicItem();
    if (track !== null && this.isInPlayList(track)) {
      TrackPlayer.remapToLocalLibrary(track);
      const progress = PersistStatus.getProgress();
      // 接续冷启动：源端在播时恢复期不应触发跳曲（同启动自动续播语义）
      if (!appConfig.getAutoPlayWhenAppStart() && !this.continuationPlaying) {
        this.initRestoring = true;
      }
      const plugin = pluginManager.getByMedia(track);
      if (plugin !== null) {
        const quality = PersistStatus.getQuality();
        // 恢复期播放代数：恢复加载期间用户播放了其他歌曲时，凭代数跳过恢复加载
        const revision = ++this.playRevision;
        this.restoreChain = plugin.methods.getMediaSource(track, quality)
          .then((newSource: MediaSource | null) => {
            if (newSource !== null && newSource.url.length > 0) {
              track.url = newSource.url;
            }
            if (this.isCurrentMusic(track)) {
              const merged = newSource !== null ? this.mergeTrackSource(track, newSource) : track;
              // 必须返回内层链：恢复链要等引擎加载/seek/续播全部完成才算落定，
              // 否则 awaitRestore 的调用方（外部打开播放、桌面卡片控制）会在旧曲
              // 加载中途就操作引擎，两条 load 并发在同一 AVPlayer 上互相 reset
              return this.setTrackSource(merged, false, revision).then((): Promise<void> => {
                this.initRestoring = false;
                // 恢复期间用户已播放其他歌曲：不再 seek/自动续播（由用户请求接管）
                if (revision !== this.playRevision) {
                  return Promise.resolve();
                }
                if (progress > 0) {
                  this.seekTo(progress);
                }
                // 启动自动续播：进度恢复完成后再播放（提前 play 会重新拉源并重置进度）
                // 接续冷启动：源端在播时强制续播，不受「启动自动续播」设置限制
                const shouldAutoPlay = appConfig.getAutoPlayWhenAppStart() || this.continuationPlaying;
                this.continuationPlaying = false;
                if (shouldAutoPlay && this.isCurrentMusic(track)) {
                  Log.debug('启动自动续播');
                  return this.play().catch((): void => {
                  });
                }
                return Promise.resolve();
              });
            }
            this.initRestoring = false;
            return Promise.resolve();
          })
          .catch(() => {
            // 拉源失败（如无窗口后台模式下插件沙箱不可用）或恢复加载失败：
            // 恢复链落定，当前曲仍保留持久化的 url/缓存源，后续 play() 走兜底
            this.initRestoring = false;
          });
      } else {
        this.initRestoring = false;
      }
      this.setCurrentMusic(track);
    }

    if (!this.serviceInited) {
      playerEngine.onEndReached = () => {
        Log.debug('队列末尾，播放下一首');
        this.ee.emit('play-end', new PlayEndEvent());
        if (this.repeatModeValue === MusicRepeatMode.SINGLE) {
          this.play(null, true).catch(() => {
          });
        } else {
          this.skipToNext().catch(() => {
          });
        }
      };
      playerEngine.onError = (message: string) => {
        Log.error('播放出错', message);
        if (this.initRestoring) {
          this.initRestoring = false;
          return;
        }
        // 切歌拉源中：旧源报错（连接被重置/缓存失效等）不应触发跳曲，
        // 新源自身的加载失败会经 load 异常走 play 的失败处理
        if (this.sourceLoadingInternal) {
          return;
        }
        this.handlePlayFail().catch(() => {
        });
      };
      playerEngine.onStateChanged = (state: PlayState) => {
        this.handleStateChanged(state);
      };
      playerEngine.onSeekDone = (_positionSec: number) => {
        this.emitProgress();
      };
      this.serviceInited = true;
    }
    this.restoreChain = this.restoreChain.catch(() => {
    });
    return Promise.resolve();
  }

  /** 等待冷启动恢复链落定（桌面卡片后台冷启动控制前调用，避免与恢复链竞态） */
  awaitRestore(): Promise<void> {
    return this.restoreChain;
  }

  private handleStateChanged(state: PlayState): void {
    const ev = new PlayStateChangedEvent();
    ev.state = state;
    this.ee.emit('play-state-changed', ev);
    if (state === PlayState.Playing) {
      // 播放中申请音频长时任务，避免退后台后被系统挂起
      BackgroundTask.startAudio();
      this.startProgressTimer();
    } else {
      this.stopProgressTimer();
      // 暂停/播完时立即落盘进度，保证应用被杀后重启可续播
      if (state === PlayState.Paused || state === PlayState.Completed) {
        this.saveProgress();
      }
      // 暂停/停止/出错/释放时取消长时任务；
      // 换曲期间的 completed→idle→playing 不经过这些状态，任务不会抖动
      if (state === PlayState.Paused || state === PlayState.Stopped ||
        state === PlayState.Completed || state === PlayState.Error ||
        state === PlayState.Released) {
        BackgroundTask.stopAudio();
      }
    }
  }

  private startProgressTimer(): void {
    if (this.progressTimer !== -1) {
      return;
    }
    this.progressTimer = setInterval(() => {
      this.emitProgress();
      this.persistProgressIfNeeded();
      this.accumulateListenDuration();
    }, 500);
  }

  private stopProgressTimer(): void {
    if (this.progressTimer !== -1) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  /**
   * 真实收听时长累计：仅 Playing 状态按倍速计数（暂停/seek 不计），
   * 切歌自动结算上一首，累计满 10s 结算一次写入播放统计
   */
  private accumulateListenDuration(): void {
    const item = this.currentMusicItem;
    if (playerEngine.state !== PlayState.Playing || item === null) {
      return;
    }
    if (this.listenDurationItem !== null && this.listenDurationItem !== item) {
      musicHistory.addListenDuration(this.listenDurationItem, this.pendingListenSeconds);
      this.pendingListenSeconds = 0;
    }
    this.listenDurationItem = item;
    this.pendingListenSeconds += 0.5 * playerEngine.currentRate;
    if (this.pendingListenSeconds >= 10) {
      musicHistory.addListenDuration(item, this.pendingListenSeconds);
      this.pendingListenSeconds = 0;
    }
  }

  private emitProgress(): void {
    const ev = new ProgressChangedEvent();
    ev.position = playerEngine.position;
    ev.duration = playerEngine.duration;
    this.ee.emit('progress-changed', ev);
  }

  /** 播放中周期性落盘进度（节流，避免高频写 preferences） */
  private persistProgressIfNeeded(): void {
    const now = Date.now();
    if (now - this.lastProgressPersistAt < TrackPlayer.PROGRESS_PERSIST_INTERVAL_MS) {
      return;
    }
    this.lastProgressPersistAt = now;
    this.saveProgress();
  }

  /** 持久化当前播放进度（供定时器/暂停/退后台/销毁时调用） */
  saveProgress(): void {
    if (this.currentMusicItem === null) {
      return;
    }
    const st = playerEngine.state;
    if (st !== PlayState.Prepared && st !== PlayState.Playing &&
      st !== PlayState.Paused && st !== PlayState.Completed) {
      return;
    }
    PersistStatus.setProgress(playerEngine.position);
  }

  // ---------------- 播放队列 ----------------

  getMusicIndexInPlayList(musicItem: MusicItem | null | undefined): number {
    if (musicItem === null || musicItem === undefined) {
      return -1;
    }
    return this.playListIndexMap.getIndex(musicItem);
  }

  isInPlayList(musicItem: MusicItem | null | undefined): boolean {
    if (musicItem === null || musicItem === undefined) {
      return false;
    }
    return this.playListIndexMap.has(musicItem);
  }

  getPlayListMusicAt(index: number): MusicItem | null {
    const playList = this.playListItems;
    const len = playList.length;
    if (len === 0) {
      return null;
    }
    return playList[(index + len) % len];
  }

  isPlayListEmpty(): boolean {
    return this.playListItems.length === 0;
  }

  addAll(musicItems: Array<MusicItem>, beforeIndex?: number, shouldShuffle?: boolean): void {
    const now = Date.now();
    let newPlayList: Array<MusicItem> = [];
    const currentPlayList = this.playListItems;
    musicItems.forEach((item: MusicItem, index: number) => {
      item.timeStamp = now;
      item.sortIndex = index;
    });

    if (beforeIndex === undefined || beforeIndex < 0) {
      // 1.1. 添加到列表末尾，并过滤掉已有的歌曲
      const filtered: Array<MusicItem> = [];
      for (const item of musicItems) {
        if (!this.isInPlayList(item)) {
          filtered.push(item);
        }
      }
      newPlayList = currentPlayList.concat(filtered);
    } else {
      // 1.2. 插入
      const indexMap = new MediaIndexMap(musicItems);
      const beforeDraft: Array<MusicItem> = [];
      for (const item of currentPlayList.slice(0, beforeIndex)) {
        if (!indexMap.has(item)) {
          beforeDraft.push(item);
        }
      }
      const afterDraft: Array<MusicItem> = [];
      for (const item of currentPlayList.slice(beforeIndex)) {
        if (!indexMap.has(item)) {
          afterDraft.push(item);
        }
      }
      newPlayList = beforeDraft.concat(musicItems).concat(afterDraft);
    }

    // 2. 列表过长时收缩
    if (newPlayList.length > MAX_PLAYLIST_SIZE) {
      newPlayList = this.shrinkPlayListToSize(
        newPlayList,
        beforeIndex !== undefined ? beforeIndex : newPlayList.length - 1,
      );
    }

    // 3. 随机
    if (shouldShuffle === true) {
      newPlayList = TrackPlayer.shuffle(newPlayList);
    }
    // 4. 设置播放列表
    this.setPlayList(newPlayList);
  }

  add(musicItem: MusicItem | Array<MusicItem>, beforeIndex?: number): void {
    this.addAll(
      Array.isArray(musicItem) ? musicItem : [musicItem],
      beforeIndex,
    );
  }

  addNext(musicItem: MusicItem | Array<MusicItem>): void {
    const shouldAutoPlay = this.isPlayListEmpty() || this.currentMusicItem === null;
    this.add(musicItem, this.currentIndex + 1);
    if (shouldAutoPlay) {
      const first = Array.isArray(musicItem) ? musicItem[0] : musicItem;
      this.play(first).catch(() => {
      });
    }
  }

  async remove(musicItem: MusicItem): Promise<void> {
    const playList = this.playListItems;
    let newPlayList: Array<MusicItem> = playList.slice();
    let currentMusic: MusicItem | null = this.currentMusicItem;
    const targetIndex = this.getMusicIndexInPlayList(musicItem);
    let shouldPlayCurrent: boolean | null = null;
    if (targetIndex === -1) {
      return;
    }
    if (this.currentIndex === targetIndex) {
      // 移除的是当前项
      newPlayList.splice(targetIndex, 1);
      if (newPlayList.length === 0) {
        currentMusic = null;
        shouldPlayCurrent = false;
      } else {
        currentMusic = newPlayList[this.currentIndex % newPlayList.length];
        shouldPlayCurrent = !TrackPlayer.musicIsPaused(playerEngine.state);
      }
      this.setCurrentMusic(currentMusic);
    } else {
      newPlayList.splice(targetIndex, 1);
    }
    this.setPlayList(newPlayList);
    if (shouldPlayCurrent === true) {
      await this.play(currentMusic, true);
    } else if (shouldPlayCurrent === false) {
      await playerEngine.stop();
    }
  }

  isCurrentMusic(musicItem: MusicItem | null | undefined): boolean {
    return MediaUtils.isSameMediaItem(musicItem, this.currentMusicItem);
  }

  // ---------------- 播放逻辑 ----------------

  async play(musicItem?: MusicItem | null, forcePlay?: boolean, similarOnly?: boolean): Promise<void> {
    // 播放代数：本函数跨多个 await，快速切歌时旧请求凭代数整体作废，
    // 防止旧请求的引擎加载/状态写入覆盖新请求（错曲根因）
    const revision = ++this.playRevision;
    const onlySimilar = similarOnly === true;
    try {
      if (musicItem === undefined || musicItem === null) {
        musicItem = this.currentMusicItem;
      }
      if (musicItem === null) {
        throw new Error(PlayFailReason.PLAY_LIST_IS_EMPTY);
      }

      // 1. 移动网络禁止播放
      const localPath = MediaUtils.getLocalPath(musicItem);
      if (Network.getInstance().isCellular &&
        !appConfig.getUseCellularNetworkPlay() &&
        localMusicSheet.isLocalMusic(musicItem) === null &&
        downloadedSheet.isLocalMusic(musicItem) === null &&
        localPath === null) {
        await playerEngine.stop();
        throw new Error(PlayFailReason.FORBID_CELLUAR_NETWORK_PLAY);
      }

      // 2. 如果是当前正在播放的音频（similarOnly 重发时强制重新走相似歌解析）
      if (!onlySimilar && this.isCurrentMusic(musicItem)) {
        if (this.loadedMusic !== null &&
          MediaUtils.isSameMediaItem(this.loadedMusic, musicItem) &&
          this.loadedMusic.url.length > 0) {
          // 2.1 当前已有源
          const state = playerEngine.state;
          if (state === PlayState.Stopped || state === PlayState.Error) {
            await this.setTrackSource(this.loadedMusic, true, revision);
          } else {
            if (forcePlay === true) {
              this.seekTo(0);
            }
            if (state !== PlayState.Playing &&
              (state === PlayState.Prepared || state === PlayState.Paused ||
                state === PlayState.Completed)) {
              await playerEngine.play();
            }
          }
          return;
        }
        // 2.2 其他情况：重新获取源
      }

      // 3. 不在播放列表中，添加到队尾
      if (!this.isInPlayList(musicItem)) {
        this.add(musicItem);
      }

      // 4. 更新当前音乐
      this.setCurrentMusic(musicItem);

      // 4.1 切歌拉源中：通知 UI 播放键转圈
      this.setSourceLoadingInternal(true);

      // 4.2 切歌：立即停掉旧源，避免网络拉源期间上一首继续出声；
      //     不 await —— pause 与拉源并行（网络源 pause 状态迁移耗时，
      //     若串行等待会拖慢整个切歌链路），切换引擎源前再等其落定
      const pauseTask: Promise<void> = playerEngine.state === PlayState.Playing
        ? playerEngine.pause().catch((): void => {
        })
        : Promise.resolve();

      // 5. 获取音源
      const plugin = pluginManager.getByName(musicItem.platform);
      const qualityOrder = Qualities.getQualityOrder(
        appConfig.getDefaultPlayQuality(),
        appConfig.getPlayQualityOrder(),
      );
      let source: MediaSource | null = null;
      // 5.0 优先查音频缓存代理的完整缓存，命中则跳过插件直接播本地缓存
      //     在线/离线均适用：避免在线时等插件解析 URL 才能播放已缓存的歌曲
      //     缓存键含音质（platform@id@quality）：同一首歌不同音质是不同音频文件，
      //     防止不同音质/换源共用一份缓存导致串台（对齐 RN SimpleCache 按 URL 缓存）
      //     id 为空的插件多首歌会共用 platform@ 键，此类歌曲不查 id 缓存（播放时回退 URL 键）
      let cachedUrl: string | null = null;
      let cachedQuality: QualityKey = 'standard';
      // similarOnly：本插件给的地址已确认播不了，跳过缓存/插件/内嵌直链，只走相似歌兜底
      if (!onlySimilar && musicItem.id.length > 0) {
        for (const quality of qualityOrder) {
          const hit = await audioCacheProxy.getCachedUrlForMediaId(musicItem.platform + '@' + musicItem.id + '@' + quality);
          if (hit !== null) {
            cachedUrl = hit;
            cachedQuality = quality;
            break;
          }
        }
      }
      if (cachedUrl !== null) {
        source = new MediaSource();
        source.url = cachedUrl;
        this.setQualityInternal(cachedQuality);
        Log.debug('缓存命中: ' + musicItem.title);
      }
      // 5.1 缓存未命中：调插件获取音源
      if (source === null && !onlySimilar) {
        for (const quality of qualityOrder) {
          if (this.isCurrentMusic(musicItem)) {
            if (plugin !== null) {
              // 拉源失败（无窗口后台模式沙箱不可用/网络异常等）不中断：
              // 落到缓存过的源或持久化 url 兜底
              try {
                const s = await plugin.methods.getMediaSource(musicItem, quality);
                source = s === null ? null : s;
              } catch (e) {
                source = null;
              }
            } else {
              source = null;
            }
            if (source !== null) {
              this.setQualityInternal(quality);
              break;
            }
          } else {
            // 已切换到其他歌曲
            return;
          }
        }
      }

      if (!this.isCurrentMusic(musicItem)) {
        return;
      }
      if (source === null && onlySimilar) {
        // 5.2 similarOnly：只用相似歌兜底换源
        source = await this.resolveSimilarSource(musicItem, qualityOrder);
        if (source === null) {
          throw new Error(PlayFailReason.INVALID_SOURCE);
        }
      } else if (source === null) {
        // 5.1 使用缓存过的源
        if (Object.keys(musicItem.source).length > 0) {
          for (const quality of qualityOrder) {
            const cached = musicItem.source[quality];
            if (cached !== undefined && cached.url.length > 0) {
              source = cached;
              this.setQualityInternal(quality);
              break;
            }
          }
        }
        // 5.2 没有源
        if (source === null && musicItem.url.length === 0) {
          source = await this.resolveSimilarSource(musicItem, qualityOrder);
          if (source === null) {
            throw new Error(PlayFailReason.INVALID_SOURCE);
          }
        } else if (source === null) {
          source = new MediaSource();
          source.url = musicItem.url;
          this.setQualityInternal('standard');
        }
      }

      // 6. 合并结果
      const track = this.mergeTrackSource(musicItem, source);

      // 7. 新增历史记录
      musicHistory.addMusic(musicItem).catch(() => {
      });

      Log.debug('获取音源成功: ' + track.title);
      // 8. 等待旧源 pause 落定（避免与引擎 reset 冲突；3s 兜底防 pause 卡死阻塞切歌）
      await Promise.race<void>([pauseTask, Delay.wait(3000)]);
      // 9. 设置音源；引擎加载失败可能是缓存的 URL 已过期（含预拉源场景），
      //    清空源缓存（保留歌词缓存）后在线重拉一次，仍失败才走原有跳过逻辑
      try {
        await this.setTrackSource(track, true, revision);
      } catch (loadErr) {
        // arkts-limited-throw：rethrow 须为 Error 类型
        const loadError = loadErr instanceof Error ? loadErr : new Error('引擎加载音源失败');
        if (!this.isCurrentMusic(musicItem)) {
          throw loadError;
        }
        MediaCache.invalidateSourceCache(musicItem);
        let freshSource: MediaSource | null = null;
        if (plugin !== null) {
          try {
            freshSource = await plugin.methods.getMediaSource(musicItem, this.qualityValue);
          } catch (fetchErr) {
            freshSource = null;
          }
        }
        if (freshSource === null || freshSource.url.length === 0) {
          // 本插件重拉也拿不到可用源：开了换源且未走相似歌时，跳过本插件/直链只走相似歌再发一次
          if (await this.trySimilarOnlyFallback(musicItem, revision, onlySimilar)) {
            return;
          }
          throw loadError;
        }
        const freshTrack = this.mergeTrackSource(musicItem, freshSource);
        try {
          await this.setTrackSource(freshTrack, true, revision);
        } catch (freshErr) {
          // 本插件给的地址仍播不了（重解析多半还是同一坏地址）：走相似歌兜底再发一次
          if (await this.trySimilarOnlyFallback(musicItem, revision, onlySimilar)) {
            return;
          }
          throw freshErr instanceof Error ? freshErr : loadError;
        }
      }

      // 9. 获取补充信息
      let info: JsonRecord | null = null;
      try {
        info = plugin !== null ? await plugin.methods.getMusicInfo(musicItem) : null;
      } catch (e) {
        info = null;
      }

      // 10. 设置补充信息
      if (info !== null && this.isCurrentMusic(musicItem)) {
        const mergedTrack = this.mergeTrackInfo(track, info);
        this.currentMusicItem = mergedTrack;
        PersistStatus.setMusicItem(mergedTrack);
        const ev = new CurrentMusicChangedEvent();
        ev.music = mergedTrack;
        this.ee.emit('current-music-changed', ev);
      }

      // 11. 预拉下一曲音源（后台静默，命中缓存后切歌秒切）
      this.schedulePrefetchNextSource();
    } catch (e) {
      // 已发起更新的播放请求：旧请求的失败不影响新请求的转圈/跳曲
      if (revision !== this.playRevision) {
        return;
      }
      // 拉源失败：结束转圈（handlePlayFail 跳下一首时会重新置 true）
      this.setSourceLoadingInternal(false);
      const message = e instanceof Error ? e.message : '';
      if (message === PlayFailReason.FORBID_CELLUAR_NETWORK_PLAY) {
        Log.warn('当前非WIFI环境，播放已停止');
        this.ee.emit('cellular-forbidden', new CellularForbiddenEvent());
      } else if (message === PlayFailReason.INVALID_SOURCE) {
        Log.debug('音源为空，播放失败');
        await this.handlePlayFail();
      } else if (message === PlayFailReason.PLAY_LIST_IS_EMPTY) {
        // 队列是空的
      } else {
        Log.error('播放失败: ' + message);
        await this.handlePlayFail();
      }
    }
  }

  async pause(): Promise<void> {
    await playerEngine.pause();
  }

  toggleRepeatMode(): void {
    const next = this.repeatModeValue === MusicRepeatMode.SHUFFLE
      ? MusicRepeatMode.SINGLE
      : (this.repeatModeValue === MusicRepeatMode.SINGLE ? MusicRepeatMode.QUEUE : MusicRepeatMode.SHUFFLE);
    this.setRepeatModeInternal(next);
  }

  /** 直接设置循环模式（供通知栏 setLoopMode 回调使用） */
  setRepeatMode(mode: MusicRepeatMode): void {
    if (mode === this.repeatModeValue) {
      return;
    }
    this.setRepeatModeInternal(mode);
  }

  /** 清空播放队列 */
  async clearPlayList(): Promise<void> {
    // 队列已清空：递增代数作废在途/排队中的切歌加载，并结束转圈
    ++this.playRevision;
    this.setPlayList([]);
    this.setCurrentMusic(null);
    this.setSourceLoadingInternal(false);
    await playerEngine.stop();
    this.loadedMusic = null;
    PersistStatus.setMusicItem(null);
    PersistStatus.setProgress(0);
  }

  async skipToNext(): Promise<void> {
    if (this.isPlayListEmpty()) {
      this.setCurrentMusic(null);
      return;
    }
    await this.play(this.getPlayListMusicAt(this.currentIndex + 1), true);
  }

  async skipToPrevious(): Promise<void> {
    if (this.isPlayListEmpty()) {
      this.setCurrentMusic(null);
      return;
    }
    await this.play(
      this.getPlayListMusicAt(this.currentIndex === -1 ? 0 : this.currentIndex - 1),
      true,
    );
  }

  /** 接续（车机流转）目标端冷启动标记：须在 setupTrackPlayer 之前调用 */
  markContinuationResume(playing: boolean): void {
    this.continuationPlaying = playing;
  }

  /**
   * 跨设备接续重定向（就地修补条目）：接续条目携带的是源设备的本地路径，
   * 本机不存在时尝试改用本机文件——
   * 1. 精确匹配（platform@id）：已下载 / 本地音乐中的同曲记录；
   * 2. 本地平台条目 id 为 md5(源设备路径) 跨设备必失配，按 标题+歌手+时长 模糊匹配本地音乐。
   * 均未命中则保持原样（走原拉源逻辑）。恢复链拉源前调用。
   */
  private static remapToLocalLibrary(item: MusicItem): void {
    const currentPath = MediaUtils.getLocalPath(item);
    if (currentPath !== null && FileUtils.exists(currentPath)) {
      return;
    }
    let matched = downloadedSheet.isLocalMusicExisting(item);
    if (matched === null) {
      matched = localMusicSheet.isLocalMusicExisting(item);
    }
    if (matched === null && item.platform === LOCAL_PLUGIN_PLATFORM) {
      matched = localMusicSheet.findExistingByTitleArtist(item.title, item.artist, item.duration);
    }
    if (matched === null) {
      return;
    }
    const matchedPath = MediaUtils.getLocalPath(matched);
    if (matchedPath === null || matchedPath.length === 0) {
      return;
    }
    Log.debug('接续条目重定向到本机文件');
    const patch = new MediaExtraProperties();
    patch.localPath = matchedPath;
    MediaExtra.patchMediaExtra(item, patch);
  }

  /**
   * 接续（车机流转）目标端热启动：直接以接续数据重建播放现场并续播
   * 失败静默（保持当前播放不中断）
   */
  async applyContinuation(queue: Array<MusicItem>, current: MusicItem | null,
    progress: number, playing: boolean, repeatMode: MusicRepeatMode): Promise<void> {
    if (current === null) {
      return;
    }
    try {
      // 1. 重建队列与循环模式（源设备本地路径先重定向到本机文件）
      const newQueue = queue.length > 0 ? queue : [current];
      newQueue.forEach((it: MusicItem): void => {
        TrackPlayer.remapToLocalLibrary(it);
      });
      TrackPlayer.remapToLocalLibrary(current);
      this.setPlayList(newQueue);
      this.setRepeatMode(repeatMode);
      // 2. 切换当前曲目（不清队列）
      this.setCurrentMusic(current);
      // 3. 拉源（复用启动恢复链逻辑：不自动播，先 seek 再播）；
      // 拉源失败（无窗口后台/网络异常）不中断：落到接续数据携带的 url 兜底
      this.initRestoring = true;
      // 接续也是一次播放请求：接续恢复期间用户播放其他歌曲时，凭代数跳过接续加载
      const revision = ++this.playRevision;
      const plugin = pluginManager.getByMedia(current);
      let newSource: MediaSource | null = null;
      if (plugin !== null) {
        try {
          newSource = await plugin.methods.getMediaSource(current, PersistStatus.getQuality());
        } catch (e) {
          newSource = null;
        }
      }
      if (!this.isCurrentMusic(current)) {
        this.initRestoring = false;
        return;
      }
      if (newSource !== null && newSource.url.length > 0) {
        current.url = newSource.url;
      }
      const merged = newSource !== null ? this.mergeTrackSource(current, newSource) : current;
      await this.setTrackSource(merged, false, revision);
      this.initRestoring = false;
      // 加载期间已切到其他歌曲：不再 seek/续播（由用户请求接管）
      if (revision !== this.playRevision) {
        return;
      }
      if (progress > 0) {
        this.seekTo(progress);
      }
      if (playing) {
        await playerEngine.play();
      }
    } catch (e) {
      this.initRestoring = false;
      Log.error('接续恢复播放现场失败');
    }
  }

  async changeQuality(newQuality: QualityKey): Promise<boolean> {
    if (newQuality === this.qualityValue) {
      return true;
    }
    const musicItem = this.currentMusicItem;
    if (musicItem === null) {
      return false;
    }
    const prevQuality = this.qualityValue;
    // 切音质也是一次播放请求：凭代数作废过期请求
    const revision = ++this.playRevision;
    try {
      const progress = playerEngine.position;
      const plugin = pluginManager.getByMedia(musicItem);
      const newSource = plugin !== null
        ? await plugin.methods.getMediaSource(musicItem, newQuality)
        : null;
      if (newSource === null || newSource.url.length === 0) {
        throw new Error(PlayFailReason.INVALID_SOURCE);
      }
      if (this.isCurrentMusic(musicItem)) {
        const playingState = playerEngine.state;
        const merged = this.mergeTrackSource(musicItem, newSource);
        // 先更新音质再加载：缓存键按新音质生成，
        // 防止新音质音频落到旧音质缓存键（音质串台 + 误删旧音质缓存）
        this.setQualityInternal(newQuality);
        await this.setTrackSource(merged, !TrackPlayer.musicIsPaused(playingState), revision);
        if (revision === this.playRevision) {
          this.seekTo(progress);
        }
      }
      return true;
    } catch (e) {
      // 加载失败回退音质标记，保持 UI 与实际播放一致；
      // 已切歌（代数已变）则不动，音质由新请求自行设置
      if (revision === this.playRevision && this.qualityValue === newQuality) {
        this.setQualityInternal(prevQuality);
      }
      return false;
    }
  }

  async playWithReplacePlayList(musicItem: MusicItem, newPlayList: Array<MusicItem>): Promise<void> {
    if (newPlayList.length === 0) {
      return;
    }
    const now = Date.now();
    if (newPlayList.length > MAX_PLAYLIST_SIZE) {
      newPlayList = this.shrinkPlayListToSize(newPlayList, this.findIndexSameItem(newPlayList, musicItem));
    }
    newPlayList.forEach((it: MusicItem, index: number) => {
      it.timeStamp = now;
      it.sortIndex = index;
    });
    this.setPlayList(
      this.repeatModeValue === MusicRepeatMode.SHUFFLE
        ? TrackPlayer.shuffle(newPlayList)
        : newPlayList,
    );
    await this.play(musicItem, true);
  }

  /**
   * 手动更换音源：用新条目替换队列中的当前项并播放
   * 返回是否成功（失败多为新音源不可用）
   */
  async changeSource(newItem: MusicItem): Promise<boolean> {
    const musicItem = this.currentMusicItem;
    if (musicItem === null) {
      return false;
    }
    const idx = this.getMusicIndexInPlayList(musicItem);
    if (idx !== -1) {
      const newPlayList = this.playListItems.slice();
      newPlayList[idx] = newItem;
      this.setPlayList(newPlayList);
    }
    await this.play(newItem, true);
    return true;
  }

  /**
   * 替换播放队列中的指定条目（非当前播放歌曲的换源，不打断播放）
   * 返回是否命中队列
   */
  replaceInQueue(oldItem: MusicItem, newItem: MusicItem): boolean {
    const idx = this.getMusicIndexInPlayList(oldItem);
    if (idx === -1) {
      return false;
    }
    const newPlayList = this.playListItems.slice();
    newPlayList[idx] = newItem;
    this.setPlayList(newPlayList);
    return true;
  }

  /**
   * 更新当前播放歌曲的封面（手动选择/搜索封面写回后调用）
   * 保证播放页与通知栏即时刷新；非当前播放歌曲或封面为空时不处理
   */
  patchArtwork(musicItem: MusicItem, artwork: string): void {
    if (artwork.length === 0 || !this.isCurrentMusic(musicItem) || this.currentMusicItem === null) {
      return;
    }
    const next = this.currentMusicItem.clone();
    next.artwork = artwork;
    this.currentMusicItem = next;
    PersistStatus.setMusicItem(next);
    const ev = new CurrentMusicChangedEvent();
    ev.music = next;
    this.ee.emit('current-music-changed', ev);
  }

  /**
   * 搜索其它插件上的同一首歌（每个插件取最优匹配），供手动换源选择
   * 并发搜索所有插件（单个插件超时 6s），总耗时约等于最慢的一个插件
   */
  async searchAlternateSources(musicItem: MusicItem): Promise<Array<MusicItem>> {
    const keyword = musicItem.alias.length > 0 ? musicItem.alias : musicItem.title;
    const plugins = pluginManager.getSearchablePlugins(SupportMediaType.Music);
    const tasks: Array<Promise<MusicItem | null>> = [];
    for (const plugin of plugins) {
      if (plugin.name === musicItem.platform) {
        continue;
      }
      tasks.push(TrackPlayer.searchBestFromPlugin(plugin, keyword, musicItem));
    }
    const results = await Promise.all(tasks);
    const candidates: Array<MusicItem> = [];
    for (const item of results) {
      if (item !== null) {
        candidates.push(item);
      }
    }
    return candidates;
  }

  /** 单插件搜索同一首歌并取最优匹配（超时/失败返回 null；分档匹配见 SimilarMatch） */
  private static async searchBestFromPlugin(
    plugin: Plugin,
    keyword: string,
    musicItem: MusicItem
  ): Promise<MusicItem | null> {
    const searchTask: Promise<SearchResult | null> =
      plugin.methods.search(keyword, 1, SupportMediaType.Music)
        .catch((_e: Object): SearchResult | null => null);
    const timeoutTask: Promise<SearchResult | null> =
      new Promise<SearchResult | null>((resolve: (v: SearchResult | null) => void) => {
        setTimeout((): void => resolve(null), 6000);
      });
    const racers: Array<Promise<SearchResult | null>> = [searchTask, timeoutTask];
    const results = await Promise.race(racers);
    if (results === null) {
      return null;
    }
    const pick = SimilarMatch.pickSimilarMusic(musicItem, results.musicData.slice(0, 5));
    return pick.item;
  }

  seekTo(progress: number): void {
    // Slider 越界回调可能给出 NaN/负数：钳位，避免脏进度被持久化并传入引擎
    const safeProgress = progress > 0 ? progress : 0;
    PersistStatus.setProgress(safeProgress);
    playerEngine.seek(safeProgress);
  }

  getProgress(): ProgressInfo {
    const info = new ProgressInfo();
    info.position = playerEngine.position;
    info.duration = playerEngine.duration;
    return info;
  }

  getRate(): number {
    return playerEngine.currentRate;
  }

  setRate(rate: number): void {
    playerEngine.setRate(rate);
    PersistStatus.setRate(rate);
  }

  async reset(): Promise<void> {
    // 递增代数作废在途/排队中的切歌加载
    ++this.playRevision;
    await playerEngine.stop();
    this.loadedMusic = null;
  }

  // ---------------- 内部状态 ----------------

  private setCurrentMusic(musicItem: MusicItem | null): void {
    if (musicItem === null) {
      this.currentIndex = -1;
      this.currentMusicItem = null;
      PersistStatus.setMusicItem(null);
      PersistStatus.setProgress(0);
      const ev = new CurrentMusicChangedEvent();
      ev.music = null;
      this.ee.emit('current-music-changed', ev);
      return;
    }
    this.currentIndex = this.getMusicIndexInPlayList(musicItem);
    this.currentMusicItem = musicItem;
    const ev = new CurrentMusicChangedEvent();
    ev.music = musicItem;
    this.ee.emit('current-music-changed', ev);
  }

  private setRepeatModeInternal(mode: MusicRepeatMode): void {
    const playList = this.playListItems;
    const prevMode = this.repeatModeValue;
    if ((prevMode === MusicRepeatMode.SHUFFLE && mode !== MusicRepeatMode.SHUFFLE) ||
      (mode === MusicRepeatMode.SHUFFLE && prevMode !== MusicRepeatMode.SHUFFLE)) {
      let newPlayList: Array<MusicItem>;
      if (mode === MusicRepeatMode.SHUFFLE) {
        newPlayList = TrackPlayer.shuffle(playList);
      } else {
        newPlayList = this.sortByTimestampAndIndex(playList, true);
      }
      this.setPlayList(newPlayList);
    }
    this.repeatModeValue = mode;
    PersistStatus.setRepeatMode(mode);
    const ev = new RepeatModeChangedEvent();
    ev.mode = mode;
    this.ee.emit('repeat-mode-changed', ev);
  }

  private setQualityInternal(quality: QualityKey): void {
    this.qualityValue = quality;
    PersistStatus.setQuality(quality);
    const ev = new QualityChangedEvent();
    ev.quality = quality;
    this.ee.emit('quality-changed', ev);
  }

  private setSourceLoadingInternal(loading: boolean): void {
    if (this.sourceLoadingInternal === loading) {
      return;
    }
    this.sourceLoadingInternal = loading;
    const ev = new SourceLoadingChangedEvent();
    ev.loading = loading;
    this.ee.emit('source-loading-changed', ev);
  }

  /**
   * 预拉下一曲音源：结果由 Plugin.getMediaSource 内部写入 MediaCache，切歌时命中缓存秒切。
   * 护栏：
   * - 仅 cacheControl 为 cache 的插件（URL 非强时效、源站可承受）
   * - 蜂窝网络且未开「移动网络播放」时跳过（遵循省流量意图）
   * - 单曲循环（下一曲=当前曲）不预拉
   * - 延迟 5s 执行：让当前曲起播/补信息优先，快速切歌时自动作废
   * - 完全静默：失败不影响主流程，切歌时缓存 miss 自动回落在线拉源
   */
  private schedulePrefetchNextSource(): void {
    const current = this.currentMusicItem;
    if (current === null) {
      return;
    }
    const next = this.getPlayListMusicAt(this.currentIndex + 1);
    if (next === null || MediaUtils.isSameMediaItem(next, current)) {
      return;
    }
    const plugin = pluginManager.getByName(next.platform);
    if (plugin === null || !plugin.hasMethod('getMediaSource') ||
      plugin.cacheControl() !== CacheControl.Cache) {
      return;
    }
    if (Network.getInstance().isCellular && !appConfig.getUseCellularNetworkPlay()) {
      return;
    }
    this.prefetchSeq += 1;
    const seq = this.prefetchSeq;
    const quality = this.qualityValue;
    Delay.wait(5000).then((): void => {
      // 已切歌或下一曲已在播：作废本次预拉
      if (seq !== this.prefetchSeq || !this.isCurrentMusic(current) || this.isCurrentMusic(next)) {
        return;
      }
      plugin.methods.getMediaSource(next, quality).then((_src: MediaSource | null): void => {
        Log.debug('预拉下一曲音源完成: ' + next.title);
      }).catch((): void => {
        // 预拉失败静默：切歌时缓存 miss 自动回落在线拉源
      });
    }).catch((): void => {
    });
  }

  /** 缓存代理 mediaId（platform@id@quality，含音质）；id 为空返回 undefined（回退 URL 键，防空 id 串台） */
  private static buildCacheMediaId(item: MusicItem, quality: QualityKey): string | undefined {
    if (item.id.length === 0) {
      return undefined;
    }
    return item.platform + '@' + item.id + '@' + quality;
  }

  /**
   * 设置音源（串行链 + 代数校验）
   * - 所有引擎加载经 sourceLoadChain 排队执行，防止两条 load 并发
   *   在同一 AVPlayer 上互相 reset（错曲根因之一）
   * - 排队/加载期间播放代数已变（更新的播放请求）则跳过本次加载及
   *   状态写入，防止旧源覆盖新源（错曲根因之二）
   */
  private setTrackSource(track: MusicItem, autoPlay: boolean = true, revision?: number): Promise<void> {
    const headers = TrackPlayer.collectHeaders(track);
    const job = async (): Promise<void> => {
      // 排队期间已发起更新的播放请求：跳过旧加载
      if (revision !== undefined && revision !== this.playRevision) {
        return;
      }
      this.loadedMusic = track.clone();
      // 缓存键含音质：同一首歌不同音质各存一份，防止串台；id 为空传 undefined 回退 URL 键
      await playerEngine.load(track.url, headers, TrackPlayer.buildCacheMediaId(track, this.qualityValue));
      // 加载期间已切到其他歌曲：不再写持久化状态/发事件（引擎由新请求的加载接管）
      if (revision !== undefined && revision !== this.playRevision) {
        return;
      }
      PersistStatus.setMusicItem(track);
      PersistStatus.setProgress(0);
      // 实际播放地址已切换：通知 UI 更新音频格式等信息
      const ev = new TrackSourceLoadedEvent();
      ev.url = track.url;
      this.ee.emit('source-loaded', ev);
      if (autoPlay) {
        await playerEngine.play();
      }
      // 音源已就绪（含自动起播）：结束播放键转圈
      this.setSourceLoadingInternal(false);
    };
    // 串行链：加载失败错误抛回给调用方（play 的重拉/跳曲逻辑），
    // 链本身吞掉错误持续可用，后续加载不受影响
    const next = this.sourceLoadChain.then(job, job);
    this.sourceLoadChain = next.catch((): void => {
    });
    return next;
  }

  private setPlayList(newPlayList: Array<MusicItem>, persist: boolean = true): void {
    this.playListItems = newPlayList;
    this.playListIndexMap = new MediaIndexMap(newPlayList);
    if (persist) {
      PersistStatus.setPlayList(newPlayList);
    }
    this.currentIndex = this.getMusicIndexInPlayList(this.currentMusicItem);
    this.ee.emit('play-list-changed', new PlayListChangedEvent());
  }

  // ---------------- 工具方法 ----------------

  private findIndexSameItem(items: Array<MusicItem>, target: MusicItem): number {
    for (let i = 0; i < items.length; ++i) {
      if (MediaUtils.isSameMediaItem(items[i], target)) {
        return i;
      }
    }
    return -1;
  }

  private shrinkPlayListToSize(queue: Array<MusicItem>, targetIndex: number): Array<MusicItem> {
    if (queue.length > MAX_PLAYLIST_SIZE) {
      if (targetIndex < TrackPlayer.HALF_MAX_PLAYLIST_SIZE) {
        return queue.slice(0, MAX_PLAYLIST_SIZE);
      }
      const right = Math.min(queue.length, targetIndex + TrackPlayer.HALF_MAX_PLAYLIST_SIZE);
      const left = Math.max(0, right - MAX_PLAYLIST_SIZE);
      return queue.slice(left, right);
    }
    return queue;
  }

  /** 合并音源：{...mediaItem, ...props, id, platform} */
  private mergeTrackSource(mediaItem: MusicItem, source: MediaSource): MusicItem {
    const merged = mediaItem.clone();
    merged.url = source.url;
    const extras: JsonRecord = {};
    for (const k of Object.keys(merged.extras)) {
      if (k !== 'headers' && k !== 'userAgent') {
        extras[k] = merged.extras[k];
      }
    }
    if (Object.keys(source.headers).length > 0) {
      const headersRec: JsonRecord = {};
      for (const k of Object.keys(source.headers)) {
        headersRec[k] = source.headers[k];
      }
      extras['headers'] = headersRec;
    }
    if (source.userAgent.length > 0) {
      extras['userAgent'] = source.userAgent;
    }
    merged.extras = extras;
    return merged;
  }

  /** 合并补充信息 */
  private mergeTrackInfo(track: MusicItem, info: JsonRecord): MusicItem {
    const baseRec = track.toPersistRecord();
    const mergedRec: JsonRecord = {};
    for (const k of Object.keys(baseRec)) {
      mergedRec[k] = baseRec[k];
    }
    for (const k of Object.keys(info)) {
      if (k === 'id' || k === 'platform') {
        continue;
      }
      const v = info[k];
      // null/undefined/空字符串不覆盖已有非空字符串值（如插件对本地文件返回空 artwork/artist，避免清空已有封面）
      if (v === null || v === undefined || (typeof v === 'string' && v.length === 0)) {
        const baseVal = baseRec[k];
        if (typeof baseVal === 'string' && baseVal.length > 0) {
          continue;
        }
      }
      mergedRec[k] = v;
    }
    return MusicItem.fromRecord(mergedRec);
  }

  private sortByTimestampAndIndex(array: Array<MusicItem>, newArray: boolean): Array<MusicItem> {
    const arr = newArray ? array.slice() : array;
    arr.sort((a: MusicItem, b: MusicItem) => {
      const ts = a.timeStamp - b.timeStamp;
      if (ts !== 0) {
        return ts;
      }
      return a.sortIndex - b.sortIndex;
    });
    return arr;
  }

  private static musicIsPaused(state: PlayState): boolean {
    return state !== PlayState.Playing;
  }

  private static shuffle(items: Array<MusicItem>): Array<MusicItem> {
    const arr = items.slice();
    for (let i = arr.length - 1; i > 0; --i) {
      const j = Math.floor(Math.random() * (i + 1));
      const tmp = arr[i];
      arr[i] = arr[j];
      arr[j] = tmp;
    }
    return arr;
  }

  /** 从 track extras 中收集播放请求头 */
  private static collectHeaders(track: MusicItem): Record<string, string> {
    const headers: Record<string, string> = {};
    const headersRec = JsonUtil.objToRecord(track.extras['headers']);
    if (headersRec !== null) {
      for (const k of Object.keys(headersRec)) {
        const v = headersRec[k];
        if (typeof v === 'string' && v.length > 0) {
          headers[k] = v;
        }
      }
    }
    const ua = track.extras['userAgent'];
    if (typeof ua === 'string' && ua.length > 0) {
      let hasUa = false;
      for (const k of Object.keys(headers)) {
        if (k.toLowerCase() === 'user-agent') {
          hasUa = true;
          break;
        }
      }
      if (!hasUa) {
        headers['User-Agent'] = ua;
      }
    }
    return headers;
  }

  private async handlePlayFail(): Promise<void> {
    if (this.handlingPlayFail) {
      return;
    }
    if (!appConfig.getAutoStopWhenError()) {
      this.handlingPlayFail = true;
      await Delay.wait(500);
      this.handlingPlayFail = false;
      await this.skipToNext();
    }
  }

  /** 相似歌兜底取源：开启「播放失败时尝试更换音源」时跨插件找相似歌并解析音源；
   *  本地/已下载歌曲不换源（避免绕过流量闸联网），找不到返回 null */
  private async resolveSimilarSource(musicItem: MusicItem,
    qualityOrder: Array<QualityKey>): Promise<MediaSource | null> {
    if (!appConfig.getTryChangeSourceWhenPlayFail() || TrackPlayer.isLocalPlaybackItem(musicItem)) {
      return null;
    }
    const similarMusic = await this.getSimilarMusic(musicItem);
    if (similarMusic === null) {
      return null;
    }
    const similarMusicPlugin = pluginManager.getByMedia(similarMusic);
    if (similarMusicPlugin === null) {
      return null;
    }
    for (const quality of qualityOrder) {
      if (!this.isCurrentMusic(musicItem)) {
        return null;
      }
      try {
        const s = await similarMusicPlugin.methods.getMediaSource(similarMusic, quality);
        if (s !== null && s.url.length > 0) {
          this.setQualityInternal(quality);
          return s;
        }
      } catch (e) {
        // 跳过该档继续尝试
      }
    }
    return null;
  }

  /** 本插件地址已确认播不了时，清缓存并仅走相似歌重发；已重试过/本地歌/未开换源返回 false */
  private async trySimilarOnlyFallback(musicItem: MusicItem, revision: number,
    onlySimilar: boolean): Promise<boolean> {
    if (revision !== this.playRevision || onlySimilar) {
      return false;
    }
    if (!appConfig.getTryChangeSourceWhenPlayFail() || TrackPlayer.isLocalPlaybackItem(musicItem)) {
      return false;
    }
    MediaCache.invalidateSourceCache(musicItem);
    await this.play(musicItem, false, true);
    return true;
  }

  /** 本地/已下载播放条目：播放失败不换相似歌（会绕过流量闸联网） */
  private static isLocalPlaybackItem(musicItem: MusicItem): boolean {
    const localPath = MediaUtils.getLocalPath(musicItem);
    return musicItem.platform === LOCAL_PLUGIN_PLATFORM ||
      localMusicSheet.isLocalMusic(musicItem) !== null ||
      downloadedSheet.isLocalMusic(musicItem) !== null ||
      (localPath !== null && localPath.length > 0);
  }

  /** 播放失败时搜索相似歌曲换源（分档匹配见 SimilarMatch，命中第 0 档即提前结束） */
  private async getSimilarMusic(musicItem: MusicItem): Promise<MusicItem | null> {
    const keyword = SimilarMatch.similarSearchTitle(musicItem);
    const plugins = pluginManager.getSearchablePlugins(SupportMediaType.Music);

    const best = new SimilarPick();

    const startTime = Date.now();
    for (const plugin of plugins) {
      // 超时：8s
      if (Date.now() - startTime > 8000) {
        break;
      }
      if (plugin.name === musicItem.platform) {
        continue;
      }
      let results: SearchResult | null = null;
      try {
        results = await plugin.methods.search(keyword, 1, SupportMediaType.Music);
      } catch (e) {
        results = null;
      }
      const candidates: Array<MusicItem> = results !== null ? results.musicData.slice(0, 5) : [];
      const pick = SimilarMatch.pickSimilarMusic(musicItem, candidates);
      if (pick.item !== null &&
        (pick.tier < best.tier || (pick.tier === best.tier && pick.score < best.score))) {
        best.item = pick.item;
        best.tier = pick.tier;
        best.score = pick.score;
      }
      if (best.tier === 0) {
        break;
      }
    }
    return best.item;
  }

  // ---------------- 事件订阅 ----------------

  onPlayEnd(cb: () => void): void {
    const wrapper: EventListenerFn = (_payload?: Object) => {
      cb();
    };
    this.ee.on('play-end', wrapper);
  }

  onCurrentMusicChanged(cb: (music: MusicItem | null) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof CurrentMusicChangedEvent) {
        cb(payload.music);
      }
    };
    this.ee.on('current-music-changed', wrapper);
    return (): void => {
      this.ee.off('current-music-changed', wrapper);
    };
  }

  onProgressChanged(cb: (position: number, duration: number) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof ProgressChangedEvent) {
        cb(payload.position, payload.duration);
      }
    };
    this.ee.on('progress-changed', wrapper);
    return (): void => {
      this.ee.off('progress-changed', wrapper);
    };
  }

  onPlayStateChanged(cb: (state: PlayState) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof PlayStateChangedEvent) {
        cb(payload.state);
      }
    };
    this.ee.on('play-state-changed', wrapper);
    return (): void => {
      this.ee.off('play-state-changed', wrapper);
    };
  }

  onPlayListChanged(cb: () => void): () => void {
    const wrapper: EventListenerFn = (_payload?: Object) => {
      cb();
    };
    this.ee.on('play-list-changed', wrapper);
    return (): void => {
      this.ee.off('play-list-changed', wrapper);
    };
  }

  onRepeatModeChanged(cb: (mode: MusicRepeatMode) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof RepeatModeChangedEvent) {
        cb(payload.mode);
      }
    };
    this.ee.on('repeat-mode-changed', wrapper);
    return (): void => {
      this.ee.off('repeat-mode-changed', wrapper);
    };
  }

  onQualityChanged(cb: (quality: QualityKey) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof QualityChangedEvent) {
        cb(payload.quality);
      }
    };
    this.ee.on('quality-changed', wrapper);
    return (): void => {
      this.ee.off('quality-changed', wrapper);
    };
  }

  onSourceLoaded(cb: (url: string) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof TrackSourceLoadedEvent) {
        cb(payload.url);
      }
    };
    this.ee.on('source-loaded', wrapper);
    return (): void => {
      this.ee.off('source-loaded', wrapper);
    };
  }

  onSourceLoadingChanged(cb: (loading: boolean) => void): () => void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof SourceLoadingChangedEvent) {
        cb(payload.loading);
      }
    };
    this.ee.on('source-loading-changed', wrapper);
    return (): void => {
      this.ee.off('source-loading-changed', wrapper);
    };
  }

  onCellularForbidden(cb: () => void): void {
    const wrapper: EventListenerFn = (_payload?: Object) => {
      cb();
    };
    this.ee.on('cellular-forbidden', wrapper);
  }
}

export const trackPlayer = new TrackPlayer();
