import { HdsBarStyle, hdsMaterial } from "@kit.UIDesignKit";
import { OrientationUtils } from "../utils/OrientationUtils";
import { EventEmitter } from "../common/EventBus";

/** 主题色预设（value 为空串表示跟随系统强调色） */
export class ThemeColorOption {
  readonly name: string;
  readonly value: string;

  constructor(name: string, value: string) {
    this.name = name;
    this.value = value;
  }
}

export const THEME_COLOR_OPTIONS: Array<ThemeColorOption> = [
  new ThemeColorOption('跟随系统', ''),
  new ThemeColorOption('蔚蓝', '#0A84FF'),
  new ThemeColorOption('青碧', '#00B8A9'),
  new ThemeColorOption('松石绿', '#34C759'),
  new ThemeColorOption('紫罗兰', '#7C5CFF'),
  new ThemeColorOption('樱花粉', '#FF6482'),
  new ThemeColorOption('绯红', '#FF453A'),
  new ThemeColorOption('暖橙', '#FF9F0A'),
  new ThemeColorOption('琥珀金', '#C99A2E')
];

/** 配置值 → 强调色（空串回落系统色） */
export function themeColorOf(value: string): ResourceColor {
  return value.length > 0 ? value : $r('sys.color.icon_emphasize');
}

@ObservedV2
class AppState{
  // nav页面控制
  @Trace pageInfos: NavPathStack = new NavPathStack();
  // tabs索引
  @Trace currTabsIndex: number = 0
  // tabs和mini折叠还是展开
  @Trace miniBarStyle: HdsBarStyle = HdsBarStyle.COLLAPSE
  // 沉浸光感参数
  @Trace materialLevel: hdsMaterial.MaterialLevel = hdsMaterial.MaterialLevel.ADAPTIVE;
  @Trace materialType: hdsMaterial.MaterialType = hdsMaterial.MaterialType.IMMERSIVE;

  // tabs和mini排列模式：1 = VERTICAL 上下两排 / 0 = HORIZONTAL 单排（API>=6.1.1(24) 生效）
  @Trace hdsBarLayoutMode: number = 1

  // 全局强调色（主题色；空 = 跟随系统 icon_emphasize）
  @Trace accentColor: ResourceColor = $r('sys.color.icon_emphasize');
  // Tab 切换过渡动画开关
  @Trace tabSwitchAnim: boolean = true;
  // 智感握姿：握持手（left / right；未开启或未识别时为 right 即常规布局）
  @Trace holdingHand: string = 'right';
  // 智感握姿开关（持久化设置，启动时由 Bootstrap 恢复，设置页切换时更新）
  @Trace smartReachEnabled: boolean = false;

  // 是否开启模糊
  @Trace isForegroundBlur: boolean = false;
  // 弹窗是否开启
  @Trace isDialogOpen: boolean = false;
  // 弹窗保存中（编辑标签等异步保存时显示 loading，防止重复点击）
  @Trace isDialogSaving: boolean = false;
  // 批量操作模式（隐藏 tab 栏，返回键退出该模式）
  @Trace isBatchMode: boolean = false;
  // 启动初始化完成（Bootstrap.setup 后置 true；首页/搜索页依赖插件系统就绪）
  @Trace bootReady: boolean = false;
  // 外部分享带入的搜索词（ExternalOpen 设置并跳转搜索页；搜索页挂载/就绪后消费并自动搜索）
  @Trace pendingSearchKeyword: string = '';
  // PC 布局路由退场动画参数（仅 PcMainLayout 的 customNavContentTransition 驱动；
  // 手机布局无该接管方，恒为默认值 1，CommonNav 绑定后对手机端为 no-op）
  @Trace pcNavExitScale: number = 1;
  @Trace pcNavExitOpacity: number = 1;
  // 当前 tab 页（我的歌单/插件）标题栏搜索框展开时登记的收起回调
  // （tab 页返回键由 Index.onBackPress 统一拦截：优先收起搜索框，再回到主页，主页弹退出确认）
  tabSearchClose: (() => void) | null = null;
  // Tab 切换计数：左滑条目以 key 引用，切换 tab 时重建行以复位左滑状态
  @Trace swipeResetTick: number = 0;
  // 静默检查更新发现的 GitHub 新版本号（空 = 暂无更新；设置页「关于」红点与关于页新版本标签共用）
  @Trace latestVersion: string = '';

  // 我的、设置页面显示样式：0 = 我的含设置入口 / 1 = 设置含我的入口 / 2 = 我的相关和设置单独显示（默认）
  // （启动时由 Bootstrap 从配置恢复；外观设置页切换时经 setMineSettingStyle 更新并广播）
  @Trace mineSettingStyle: number = 2;
  // 显示样式变化事件（Index 监听后重置 tab 选中态，避免选中索引越界）
  tabStyleChanged: EventEmitter = new EventEmitter();

  /** 更新显示样式（唯一入口：改状态并广播，供 tab 栏/侧边栏即时重建） */
  setMineSettingStyle(style: number): void {
    if (style === this.mineSettingStyle) {
      return;
    }
    this.mineSettingStyle = style;
    this.tabStyleChanged.emit('changed');
  }

  /**
   * 屏幕避让及断点
   */
  // 顶部避让
  @Trace topRect: number = 0;
  // 底部避让
  @Trace bottomRect: number = 0;
  // PC 自由窗口右上角系统三键区（最小化/最大化/关闭）避让宽度（vp；0 = 非自由窗口/无三键）
  // 标题栏经 setWindowDecorVisible(false) 隐藏后三键下沉到页面内，PcTitleBar 右侧需避让
  @Trace decorButtonWidth: number = 0;

  // 横断点
  @Trace WidthBp: number = 0;
  // 竖断点
  @Trace HeightBp: number = 0;

  // 窗口宽度（vp，随旋转/分屏/折叠更新）
  @Trace screenWidth: number = 0;
  // 窗口高度（vp）
  @Trace screenHeight: number = 0;
  // 物理屏宽度（vp，启动时采集；与窗口宽度差值判定是否以窗口方式运行）
  @Trace displayWidth: number = 0;

  // 超宽横屏（宽/高比 ≥ 2.05：手机横屏/车机屏均满足）时系统不绘制状态栏，
  // 顶部避让应归零、标题栏不再避让安全区，避免顶部大片空白；
  // 由 ScreenInfo.applyTopAvoid 基于主窗口实时矩形统一写入，
  // 平板（<1.6）与折叠屏宽幅展开态（≈2.0）状态栏仍在，不命中
  @Trace ultraWideLandscape: boolean = false;

  // PC 风格侧边栏展开/收起（窗口/PC 布局生效）
  @Trace sidebarExpanded: boolean = true;

  // ---------------- 车载/驾驶模式 ----------------
  // 智慧出行（HiCar/超级桌面/流转）已连接
  @Trace smartMobilityConnected: boolean = false;
  // 应用当前显示在车机屏（虚拟屏）上
  @Trace onCarScreen: boolean = false;
  // 手动开启的车载模式（设置页开关，持久化；未连车机也可手动开启驾驶界面）
  @Trace carModeManual: boolean = false;
  // 驾驶模式 UI 生效中 = carModeManual（统一经 refreshCarMode 维护）；
  // 车机屏不再自动进入驾驶界面（否则车机屏上 CarModeView 无退出按钮会被困住），仅手动开启
  @Trace carModeActive: boolean = false;

  /** 重算驾驶模式是否生效（状态唯一入口，避免多处直写导致漂移） */
  refreshCarMode(): void {
    const active = this.carModeManual;
    if (active === this.carModeActive) {
      return;
    }
    this.carModeActive = active;
    // 进入驾驶界面强制横屏；退出时恢复外观设置的屏幕方向
    OrientationUtils.apply(active);
  }
}

export const appState: AppState = new AppState()