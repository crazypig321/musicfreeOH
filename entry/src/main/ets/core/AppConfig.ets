import { KVStore } from '../infra/KVStore';
import { JsonUtil, JsonRecord } from '../utils/JsonUtil';
import { QualityKey, qualityFromStr } from '../common/model/MediaTypes';
import { PathConst } from '../common/PathConst';

/**
 * 配置键定义（对应 IAppConfigProperties）
 */
export class ConfigKeys {
  static readonly SCHEMA = '$schema';
  static readonly AUTO_PLAY_WHEN_APP_START = 'basic.autoPlayWhenAppStart';
  static readonly USE_CELLULAR_NETWORK_PLAY = 'basic.useCelluarNetworkPlay';
  static readonly USE_CELLULAR_NETWORK_DOWNLOAD = 'basic.useCelluarNetworkDownload';
  static readonly MAX_DOWNLOAD = 'basic.maxDownload';
  static readonly CLICK_MUSIC_IN_SEARCH = 'basic.clickMusicInSearch';
  static readonly DOWNLOAD_PATH = 'basic.downloadPath';
  static readonly NOT_INTERRUPT = 'basic.notInterrupt';
  static readonly TEMP_REMOTE_DUCK = 'basic.tempRemoteDuck';
  static readonly TEMP_REMOTE_DUCK_VOLUME = 'basic.tempRemoteDuckVolume';
  static readonly AUTO_STOP_WHEN_ERROR = 'basic.autoStopWhenError';
  static readonly MAX_CACHE_SIZE = 'basic.maxCacheSize';
  static readonly DEFAULT_PLAY_QUALITY = 'basic.defaultPlayQuality';
  static readonly PLAY_QUALITY_ORDER = 'basic.playQualityOrder';
  static readonly DEFAULT_DOWNLOAD_QUALITY = 'basic.defaultDownloadQuality';
  static readonly DOWNLOAD_QUALITY_ORDER = 'basic.downloadQualityOrder';
  static readonly DOWNLOAD_TASK_INTERVAL = 'basic.downloadTaskInterval';
  static readonly DOWNLOAD_SIMPLE_FILENAME = 'basic.downloadSimpleFilename';
  static readonly MAX_HISTORY_LEN = 'basic.maxHistoryLen';
  static readonly MUSIC_ORDER_IN_LOCAL_SHEET = 'basic.musicOrderInLocalSheet';
  static readonly AUTO_UPDATE_PLUGIN = 'basic.autoUpdatePlugin';
  static readonly NOT_CHECK_PLUGIN_VERSION = 'basic.notCheckPluginVersion';
  static readonly IGNORE_PLUGIN_APP_VERSION = 'basic.ignorePluginAppVersion';
  static readonly LAZY_LOAD_PLUGIN = 'basic.lazyLoadPlugin';
  static readonly TRY_CHANGE_SOURCE_WHEN_PLAY_FAIL = 'basic.tryChangeSourceWhenPlayFail';
  static readonly LYRIC_AUTO_SEARCH_LYRIC = 'lyric.autoSearchLyric';
  static readonly LYRIC_FONT_SIZE = 'lyric.fontSize';
  static readonly LYRIC_ALIGNMENT = 'lyric.alignment';
  static readonly LYRIC_SHOW_TRANSLATION = 'lyric.showTranslation';
  static readonly LYRIC_SHOW_ROMANIZATION = 'lyric.showRomanization';
  static readonly FLOAT_LYRIC_ENABLED = 'floatLyric.enabled';
  static readonly FLOAT_LYRIC_LOCKED = 'floatLyric.locked';
  static readonly FLOAT_LYRIC_POS_Y = 'floatLyric.posY';
  static readonly FLOAT_LYRIC_FONT_SIZE = 'floatLyric.fontSize';
  static readonly FLOAT_LYRIC_COLOR = 'floatLyric.color';
  static readonly FLOAT_LYRIC_BG = 'floatLyric.background';
  static readonly FLOAT_LYRIC_SHOW_TRANSLATION = 'floatLyric.showTranslation';
  static readonly FLOAT_LYRIC_WINDOW_SIZE = 'floatLyric.windowSize';
  static readonly LOCAL_MUSIC_AUTO_MATCH_COVER = 'localMusic.autoMatchCover';
  static readonly COVER_WRITE_TO_FILE = 'cover.writeToFile';
  static readonly EQ_ENABLED = 'eq.enabled';
  static readonly EQ_PRESET = 'eq.preset';
  static readonly EQ_GAINS = 'eq.gains';
  static readonly EQ_USER_PRESETS = 'eq.userPresets';
  static readonly BACKUP_RESUME_MODE = 'backup.resumeMode';
  static readonly BACKUP_INCLUDE_PLUGIN_DATA = 'backup.includePluginData';
  static readonly APPEARANCE_THEME_COLOR = 'appearance.themeColor';
  static readonly APPEARANCE_COLOR_MODE = 'appearance.colorMode';
  static readonly APPEARANCE_MATERIAL_TYPE = 'appearance.materialType';
  static readonly APPEARANCE_MATERIAL_LEVEL = 'appearance.materialLevel';
  static readonly APPEARANCE_BAR_LAYOUT_MODE = 'appearance.barLayoutMode';
  static readonly APPEARANCE_PLAYER_EXPAND_ANIM = 'appearance.playerExpandAnim';
  static readonly APPEARANCE_TAB_SWITCH_ANIM = 'appearance.tabSwitchAnim';
  static readonly APPEARANCE_MINE_SETTING_STYLE = 'appearance.mineSettingStyle';
  static readonly APPEARANCE_SMART_REACH = 'appearance.smartReach';
  static readonly APPEARANCE_ORIENTATION = 'appearance.orientation';
  static readonly APPEARANCE_CAR_MODE = 'appearance.carMode';
  static readonly HOME_SELECTED_PLUGIN = 'home.selectedPlugin';
  static readonly PLUGIN_SUBSCRIBE_URL = 'plugin.subscribeUrl';
  static readonly UPDATE_PROXY_DOWNLOAD = 'update.proxyDownload';
  static readonly UPDATE_LAST_CHANGELOG_VERSION = 'update.lastChangelogVersion';
  static readonly WEBDAV_URL = 'webdav.url';
  static readonly WEBDAV_PATH = 'webdav.path';
  static readonly WEBDAV_USERNAME = 'webdav.username';
  static readonly WEBDAV_PASSWORD = 'webdav.password';
  static readonly WEBDAV_AUTO_BACKUP_ON_EXIT = 'webdav.autoBackupOnExit';
  static readonly WEBDAV_MAX_BACKUP_COUNT = 'webdav.maxBackupCount';
  static readonly DEBUG_ERROR_LOG = 'debug.errorLog';
  static readonly DEBUG_TRACE_LOG = 'debug.traceLog';
  static readonly DEBUG_DEV_LOG = 'debug.devLog';
}

/**
 * 应用配置中心（移植自 appConfig.ts，去掉 AsyncStorage 迁移逻辑）
 */
export class AppConfig {
  private store(): KVStore {
    return KVStore.getOrCreate('App.config');
  }

  setup(): Promise<void> {
    const store = this.store();
    if (!store.contains(ConfigKeys.SCHEMA)) {
      store.set(ConfigKeys.SCHEMA, '"2"');
    }
    return Promise.resolve();
  }

  /** 写入配置（value 为 JSON 可序列化值；null 表示删除） */
  setConfig(key: string, value: Object | null): void {
    const store = this.store();
    if (value === null) {
      store.delete(key);
    } else {
      store.set(key, JsonUtil.safeStringify(value));
    }
  }

  /** 读取原始 JSON Record */
  getConfigRecord(key: string): JsonRecord | null {
    return JsonUtil.parseRecord(this.store().get(key));
  }

  getString(key: string, def: string = ''): string {
    const v = JsonUtil.parseString(this.store().get(key));
    return v === null ? def : v;
  }

  getBoolean(key: string, def: boolean): boolean {
    const v = JsonUtil.parseBoolean(this.store().get(key));
    return v === null ? def : v;
  }

  getNumber(key: string, def: number): number {
    const v = JsonUtil.parseNumber(this.store().get(key));
    return v === null ? def : v;
  }

  // ---------- 业务化 getter（含默认值，与原版设置页默认值一致） ----------

  getWebdavUrl(): string {
    return this.getString(ConfigKeys.WEBDAV_URL, '');
  }

  getWebdavPath(): string {
    return this.getString(ConfigKeys.WEBDAV_PATH, '');
  }

  getWebdavUsername(): string {
    return this.getString(ConfigKeys.WEBDAV_USERNAME, '');
  }

  getWebdavPassword(): string {
    return this.getString(ConfigKeys.WEBDAV_PASSWORD, '');
  }

  /** 退出应用前自动备份到 WebDAV（默认关闭） */
  getWebdavAutoBackupOnExit(): boolean {
    return this.getBoolean(ConfigKeys.WEBDAV_AUTO_BACKUP_ON_EXIT, false);
  }

  /** WebDAV 备份保留数量（超出部分删除最老备份；默认 10，范围 1-50） */
  getWebdavMaxBackupCount(): number {
    return this.getNumber(ConfigKeys.WEBDAV_MAX_BACKUP_COUNT, 10);
  }

  /** 导出全部设置（备份用；排除 WebDAV 账密等敏感项） */
  exportSettings(): Record<string, string> {
    const out: Record<string, string> = {};
    const data = this.store().exportData();
    for (const key of Object.keys(data)) {
      if (key === ConfigKeys.WEBDAV_USERNAME || key === ConfigKeys.WEBDAV_PASSWORD ||
        key === ConfigKeys.SCHEMA) {
        continue;
      }
      out[key] = data[key];
    }
    return out;
  }

  /** 从备份导入设置（仅写入备份中存在的键，不覆盖 WebDAV 账密，不删除本地其余键） */
  importSettings(data: Record<string, string>): void {
    const store = this.store();
    for (const key of Object.keys(data)) {
      if (key === ConfigKeys.WEBDAV_USERNAME || key === ConfigKeys.WEBDAV_PASSWORD ||
        key === ConfigKeys.SCHEMA) {
        continue;
      }
      store.set(key, data[key]);
    }
  }

  getAutoPlayWhenAppStart(): boolean {
    return this.getBoolean(ConfigKeys.AUTO_PLAY_WHEN_APP_START, false);
  }

  getUseCellularNetworkPlay(): boolean {
    return this.getBoolean(ConfigKeys.USE_CELLULAR_NETWORK_PLAY, false);
  }

  getUseCellularNetworkDownload(): boolean {
    return this.getBoolean(ConfigKeys.USE_CELLULAR_NETWORK_DOWNLOAD, false);
  }

  getMaxDownload(): number {
    return this.getNumber(ConfigKeys.MAX_DOWNLOAD, 3);
  }

  /** 在线音乐缓存上限（字节，默认 512M，对齐 RN basic.maxCacheSize） */
  getMaxCacheSize(): number {
    return this.getNumber(ConfigKeys.MAX_CACHE_SIZE, 512 * 1024 * 1024);
  }

  getNotInterrupt(): boolean {
    return this.getBoolean(ConfigKeys.NOT_INTERRUPT, false);
  }

  getTempRemoteDuck(): string {
    return this.getString(ConfigKeys.TEMP_REMOTE_DUCK, 'pause');
  }

  getTempRemoteDuckVolume(): number {
    return this.getNumber(ConfigKeys.TEMP_REMOTE_DUCK_VOLUME, 0.3);
  }

  getAutoStopWhenError(): boolean {
    return this.getBoolean(ConfigKeys.AUTO_STOP_WHEN_ERROR, false);
  }

  getDefaultPlayQuality(): QualityKey {
    return qualityFromStr(this.getString(ConfigKeys.DEFAULT_PLAY_QUALITY, 'high'));
  }

  getPlayQualityOrder(): string {
    return this.getString(ConfigKeys.PLAY_QUALITY_ORDER, 'desc');
  }

  getDefaultDownloadQuality(): QualityKey {
    return qualityFromStr(this.getString(ConfigKeys.DEFAULT_DOWNLOAD_QUALITY, 'high'));
  }

  getDownloadQualityOrder(): string {
    return this.getString(ConfigKeys.DOWNLOAD_QUALITY_ORDER, 'desc');
  }

  /** 下载任务启动间隔（秒，0 表示不间隔） */
  getDownloadTaskInterval(): number {
    return this.getNumber(ConfigKeys.DOWNLOAD_TASK_INTERVAL, 0);
  }

  /** 下载文件简洁命名（歌曲名-歌手，默认关闭） */
  getDownloadSimpleFilename(): boolean {
    return this.getBoolean(ConfigKeys.DOWNLOAD_SIMPLE_FILENAME, false);
  }

  getMaxHistoryLen(): number {
    return this.getNumber(ConfigKeys.MAX_HISTORY_LEN, 50);
  }

  getMusicOrderInLocalSheet(): string {
    return this.getString(ConfigKeys.MUSIC_ORDER_IN_LOCAL_SHEET, '');
  }

  getAutoUpdatePlugin(): boolean {
    return this.getBoolean(ConfigKeys.AUTO_UPDATE_PLUGIN, false);
  }

  getNotCheckPluginVersion(): boolean {
    return this.getBoolean(ConfigKeys.NOT_CHECK_PLUGIN_VERSION, false);
  }

  /** 忽略插件声明的应用版本要求（实验性） */
  getIgnorePluginAppVersion(): boolean {
    return this.getBoolean(ConfigKeys.IGNORE_PLUGIN_APP_VERSION, false);
  }

  getLazyLoadPlugin(): boolean {
    return this.getBoolean(ConfigKeys.LAZY_LOAD_PLUGIN, false);
  }

  /** 我的、设置页面显示样式：0 = 我的含设置入口 / 1 = 设置含我的入口 / 2 = 我的相关和设置单独显示（默认） */
  getMineSettingStyle(): number {
    const v = this.getNumber(ConfigKeys.APPEARANCE_MINE_SETTING_STYLE, 2);
    return v >= 0 && v <= 2 ? v : 2;
  }

  setMineSettingStyle(style: number): void {
    this.setConfig(ConfigKeys.APPEARANCE_MINE_SETTING_STYLE, style >= 0 && style <= 2 ? style : 2);
  }

  /** 首页当前使用的插件（用户在首页右上角菜单选择；空串表示未选择、跟随默认） */
  getHomeSelectedPlugin(): string {
    return this.getString(ConfigKeys.HOME_SELECTED_PLUGIN, '');
  }

  setHomeSelectedPlugin(pluginName: string): void {
    if (pluginName.length === 0) {
      this.setConfig(ConfigKeys.HOME_SELECTED_PLUGIN, null);
    } else {
      this.setConfig(ConfigKeys.HOME_SELECTED_PLUGIN, pluginName);
    }
  }

  getTryChangeSourceWhenPlayFail(): boolean {
    return this.getBoolean(ConfigKeys.TRY_CHANGE_SOURCE_WHEN_PLAY_FAIL, true);
  }

  getLyricAutoSearchLyric(): boolean {
    return this.getBoolean(ConfigKeys.LYRIC_AUTO_SEARCH_LYRIC, true);
  }

  /** 歌词字体大小档位：0 小 / 1 标准 / 2 大 / 3 特大（默认标准） */
  getLyricFontSize(): number {
    const v = this.getNumber(ConfigKeys.LYRIC_FONT_SIZE, 1);
    return v >= 0 && v <= 3 ? v : 1;
  }

  /** 歌词对齐方式：left / center / right（默认居中） */
  getLyricAlignment(): string {
    const v = this.getString(ConfigKeys.LYRIC_ALIGNMENT, 'center');
    return v === 'left' || v === 'right' ? v : 'center';
  }

  /** 歌词翻译显示开关（默认开启） */
  getLyricShowTranslation(): boolean {
    return this.getBoolean(ConfigKeys.LYRIC_SHOW_TRANSLATION, true);
  }

  /** 歌词音译（罗马音）显示开关（默认开启） */
  getLyricShowRomanization(): boolean {
    return this.getBoolean(ConfigKeys.LYRIC_SHOW_ROMANIZATION, true);
  }

  // ---------- 悬浮歌词（桌面歌词） ----------

  /** 悬浮歌词开关（默认关闭） */
  getFloatLyricEnabled(): boolean {
    return this.getBoolean(ConfigKeys.FLOAT_LYRIC_ENABLED, false);
  }

  /** 悬浮歌词锁定（点击穿透，默认关闭） */
  getFloatLyricLocked(): boolean {
    return this.getBoolean(ConfigKeys.FLOAT_LYRIC_LOCKED, false);
  }

  /** 悬浮歌词垂直位置（px，-1 表示未记录、使用默认位置） */
  getFloatLyricPosY(): number {
    return this.getNumber(ConfigKeys.FLOAT_LYRIC_POS_Y, -1);
  }

  setFloatLyricPosY(y: number): void {
    this.setConfig(ConfigKeys.FLOAT_LYRIC_POS_Y, y);
  }

  /** 悬浮歌词字号（fp，默认 18，范围 12-32） */
  getFloatLyricFontSize(): number {
    const v = this.getNumber(ConfigKeys.FLOAT_LYRIC_FONT_SIZE, 18);
    return v >= 12 && v <= 32 ? v : 18;
  }

  /** 悬浮歌词字体颜色（#AARRGGBB，默认白色） */
  getFloatLyricColor(): string {
    const v = this.getString(ConfigKeys.FLOAT_LYRIC_COLOR, '#FFFFFFFF');
    return v.length > 0 ? v : '#FFFFFFFF';
  }

  /** 悬浮歌词背景样式：dark 深色 / light 浅色 / cover 封面（默认 dark） */
  getFloatLyricBg(): string {
    const v = this.getString(ConfigKeys.FLOAT_LYRIC_BG, 'dark');
    return v === 'light' || v === 'cover' ? v : 'dark';
  }

  /** 悬浮歌词翻译行开关（默认开启） */
  getFloatLyricShowTranslation(): boolean {
    return this.getBoolean(ConfigKeys.FLOAT_LYRIC_SHOW_TRANSLATION, true);
  }

  /** 悬浮歌词画中画窗口高度（px，默认 80，范围 60-200） */
  getFloatLyricWindowSize(): number {
    const v = this.getNumber(ConfigKeys.FLOAT_LYRIC_WINDOW_SIZE, 80);
    return v >= 60 && v <= 200 ? v : 80;
  }

  getDownloadPath(): string {
    const p = this.getString(ConfigKeys.DOWNLOAD_PATH, '');
    return p.length > 0 ? p : PathConst.downloadMusicPath;
  }

  getPluginSubscribeUrl(): string {
    return this.getString(ConfigKeys.PLUGIN_SUBSCRIBE_URL, '');
  }

  /** 检查更新：下载新版本时优先走国内代理加速（默认关闭：直连优先，代理仅作回退） */
  getUpdateProxyDownload(): boolean {
    return this.getBoolean(ConfigKeys.UPDATE_PROXY_DOWNLOAD, false);
  }

  setUpdateProxyDownload(enabled: boolean): void {
    this.setConfig(ConfigKeys.UPDATE_PROXY_DOWNLOAD, enabled);
  }

  /** 更新日志已展示到的版本号（空 = 尚未记录，首次安装） */
  getUpdateLastChangelogVersion(): string {
    return this.getString(ConfigKeys.UPDATE_LAST_CHANGELOG_VERSION, '');
  }

  setUpdateLastChangelogVersion(version: string): void {
    this.setConfig(ConfigKeys.UPDATE_LAST_CHANGELOG_VERSION, version);
  }

  /** 主题色（空串 = 跟随系统） */
  getAppearanceThemeColor(): string {
    return this.getString(ConfigKeys.APPEARANCE_THEME_COLOR, '');
  }

  /** 深浅模式：system / light / dark */
  getAppearanceColorMode(): string {
    const v = this.getString(ConfigKeys.APPEARANCE_COLOR_MODE, 'system');
    return v === 'light' || v === 'dark' ? v : 'system';
  }

  /** 沉浸光感材质：immersive / adaptive / none */
  getAppearanceMaterialType(): string {
    const v = this.getString(ConfigKeys.APPEARANCE_MATERIAL_TYPE, 'immersive');
    return v === 'adaptive' || v === 'none' ? v : 'immersive';
  }

  /** 底部栏排列模式：1 上下两排 / 0 单排 */
  getAppearanceBarLayoutMode(): number {
    return this.getNumber(ConfigKeys.APPEARANCE_BAR_LAYOUT_MODE, 1) === 0 ? 0 : 1;
  }

  /** 播放页展开/收起一镜到底动画 */
  getPlayerExpandAnim(): boolean {
    return this.getBoolean(ConfigKeys.APPEARANCE_PLAYER_EXPAND_ANIM, true);
  }

  /** Tab 切换过渡动画 */
  getTabSwitchAnim(): boolean {
    return this.getBoolean(ConfigKeys.APPEARANCE_TAB_SWITCH_ANIM, true);
  }

  /** 智感握姿（适人握持） */
  getSmartReachEnabled(): boolean {
    return this.getBoolean(ConfigKeys.APPEARANCE_SMART_REACH, false);
  }

  /** 车载模式（手动开启驾驶界面；连接车机时无论开关与否均自动进入） */
  getCarModeEnabled(): boolean {
    return this.getBoolean(ConfigKeys.APPEARANCE_CAR_MODE, false);
  }

  setCarModeEnabled(enabled: boolean): void {
    this.setConfig(ConfigKeys.APPEARANCE_CAR_MODE, enabled);
  }

  /** 屏幕方向：portrait / landscape / system */
  getAppearanceOrientation(): string {
    const v = this.getString(ConfigKeys.APPEARANCE_ORIENTATION, 'system');
    return v === 'portrait' || v === 'landscape' ? v : 'system';
  }

  /** 备份时同时导出插件配置变量（含账号、Cookie 等敏感信息，默认关闭） */
  getBackupIncludePluginData(): boolean {
    return this.getBoolean(ConfigKeys.BACKUP_INCLUDE_PLUGIN_DATA, false);
  }

  setBackupIncludePluginData(enabled: boolean): void {
    this.setConfig(ConfigKeys.BACKUP_INCLUDE_PLUGIN_DATA, enabled);
  }

  /** 本地音乐自动匹配音乐封面（导入时提取内嵌封面并回填网络封面） */
  getLocalMusicAutoMatchCover(): boolean {
    return this.getBoolean(ConfigKeys.LOCAL_MUSIC_AUTO_MATCH_COVER, true);
  }

  /** 匹配封面后写入音频文件内嵌标签（单曲手动/自动与批量搜索统一开关，默认关闭） */
  getCoverWriteToFile(): boolean {
    return this.getBoolean(ConfigKeys.COVER_WRITE_TO_FILE, false);
  }

  // ---------- 均衡器 ----------

  /** 均衡器开关（默认关闭） */
  getEqEnabled(): boolean {
    return this.getBoolean(ConfigKeys.EQ_ENABLED, false);
  }

  setEqEnabled(enabled: boolean): void {
    this.setConfig(ConfigKeys.EQ_ENABLED, enabled);
  }

  /** 均衡器预设名（自定义 = 'custom'，默认 'default'） */
  getEqPreset(): string {
    const v = this.getString(ConfigKeys.EQ_PRESET, 'default');
    return v.length > 0 ? v : 'default';
  }

  setEqPreset(preset: string): void {
    this.setConfig(ConfigKeys.EQ_PRESET, preset);
  }

  /** 均衡器 10 段增益（dB，逗号分隔存储；无效回退全 0） */
  getEqGains(): Array<number> {
    const raw = this.getString(ConfigKeys.EQ_GAINS, '');
    if (raw.length === 0) {
      return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    }
    const parts = raw.split(',');
    const gains: Array<number> = [];
    for (const p of parts) {
      const v = Number(p);
      gains.push(Number.isNaN(v) ? 0 : v);
    }
    if (gains.length !== 10) {
      return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    }
    return gains;
  }

  setEqGains(gains: Array<number>): void {
    const parts: Array<string> = [];
    for (const g of gains) {
      parts.push(g.toString());
    }
    this.setConfig(ConfigKeys.EQ_GAINS, parts.join(','));
  }

  /** 用户保存的均衡器预设（JSON 字符串，形如 [{"name":"我的预设","gains":[1,2,...]}]） */
  getEqUserPresets(): string {
    return this.getString(ConfigKeys.EQ_USER_PRESETS, '');
  }

  setEqUserPresets(json: string): void {
    this.setConfig(ConfigKeys.EQ_USER_PRESETS, json);
  }

  /** 沉浸光感材质等级：exquisite 精致 / gentle 轻柔 / smooth 顺滑 / adaptive 跟随系统 */
  getAppearanceMaterialLevel(): string {
    const v = this.getString(ConfigKeys.APPEARANCE_MATERIAL_LEVEL, 'adaptive');
    return v === 'exquisite' || v === 'gentle' || v === 'smooth' ? v : 'adaptive';
  }
}

export const appConfig = new AppConfig();
