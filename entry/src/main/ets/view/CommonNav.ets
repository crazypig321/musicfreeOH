import { BlurStrategy,
  HdsNavDestination,
  HdsNavigationTitle,
  HdsNavigationMenuItemOptions,
  HdsTabs,
  HdsTabsController,
  HdsBarWidthRangeOptions,
  ScrollEffectType,
  TitleBarContentOptions,
  BottomBuilderParams,
  HideMode} from "@kit.UIDesignKit";
import { appState } from "../entryability/AppState";
import { LengthMetrics } from "@kit.ArkUI";
import { PlayBar } from "./PlayBar";
import { themeUtils } from "../utils/ThemeUtils";
import { playerAnim, PlayerExpandAnimController } from "../utils/PlayerExpandAnim";
import { appConfig } from "../core/AppConfig";
import { contentMaxWidthVp, useSidebarLayout } from "../utils/BreakpointUtils";

export function titleBarOf(mainTitle: ResourceStr, subTitle?: ResourceStr,
  menus?: Array<HdsNavigationMenuItemOptions>, bottomBuilder?: BottomBuilderParams): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
    subTitle: subTitle
  };
  const options: TitleBarContentOptions = {
    title: title
  };
  if (menus !== undefined && menus.length > 0) {
    options.menu = {
      value: menus
    };
  }
  options.bottomBuilder = bottomBuilder
  return options;
}

@ComponentV2
export struct CommonNav{
  private tabsController: HdsTabsController = new HdsTabsController();
  @Param titleBarOp?: TitleBarContentOptions = undefined
  @Param isHideBackButton: boolean = false // 返回 true 拦截系统返回
  /** 内嵌模式：作为 TabContent 内容挂载（五个主 tab 页），非路由 NavDestination。
   *  不参与 PC 路由转场（scale/opacity/systemTransition 全部旁路）——
   *  PC pop 退场会把全局 pcNavExit* 动画到 0，内嵌实例若绑定会跟着变透明且无人复位，导致整页空白 */
  @Param embedded: boolean = false
  @Param avoidLayoutSafeArea: boolean = true
  @Param isShowPlayBar: boolean = false
  @Param scroller: Scroller | undefined = undefined
  /** 强制绑定标题栏滚动效果的滚动器集合（多列表页传入稳定实例；不传则绑定单个 scroller） */
  @Param bindScrollers: Array<Scroller> | undefined = undefined
  @Param isSearchBarScroller: boolean = true
  /** 双击标题栏区域时列表回滚到顶部 */
  @Param doubleTapToTop: boolean = false
  @Param scrollToTopYOffset: number = 0
  @Event backPressed: () => boolean = (): boolean => false

  @BuilderParam content: () => void;

  /** 上一次标题栏单击时间（300ms 内两次单击视为双击） */
  private lastTitleTapTime: number = 0;
  /** 页面宽度（vp，用于排除右侧菜单按钮区域） */
  private pageWidthVp: number = 0;
  /** 二级页 tabbar 槽位尺寸（供 PlayBar 一镜到底锚点计算） */
  @Local tabBarSlotW: number = 0;
  @Local tabBarSlotH: number = 0;

  aboutToAppear(): void {
    // PC 布局 pop 退场后全局透明度停在 0，而 push(replacePath) 不触发 customNavContentTransition
    // 复位回调，新页会以透明挂载导致内容空白——此处挂载时自复位（手机端恒为 1，永不写入；
    // 内嵌 tab 页不绑定转场参数，无需复位——切 tab 挂载时复位反而会打断 pop 退场动画）
    if (!this.embedded &&
      (appState.pcNavExitOpacity !== 1 || appState.pcNavExitScale !== 1)) {
      appState.pcNavExitOpacity = 1;
      appState.pcNavExitScale = 1;
    }
  }

  /** 标题栏区域触摸：双击回滚到顶部 */
  private handleTouch(event: TouchEvent): void {
    if (!this.doubleTapToTop || this.scroller === undefined) {
      return;
    }
    if (event.type !== TouchType.Down) {
      return;
    }
    const t = event.touches[0];
    // 仅响应标题栏带（状态栏下方 56vp 内）
    if (t.windowY < appState.topRect || t.windowY > appState.topRect + 56) {
      return;
    }
    // 避开左侧返回键与右侧菜单按钮
    if (!this.isHideBackButton && t.windowX < 72) {
      return;
    }
    if (this.pageWidthVp > 0 && t.windowX > this.pageWidthVp - 130) {
      return;
    }
    const now = Date.now();
    if (this.lastTitleTapTime > 0 && now - this.lastTitleTapTime <= 300) {
      this.lastTitleTapTime = 0;
      this.scroller.scrollTo({ xOffset: 0, yOffset: this.scrollToTopYOffset, animation: { duration: 250, curve: Curve.EaseOut } });
    } else {
      this.lastTitleTapTime = now;
    }
  }

  build() {
    HdsNavDestination() {
      // PC 侧边栏布局下不渲染页面级迷你条（Index 全局悬浮 PlayBar 常驻覆盖所有页面）
      if (this.isShowPlayBar &&
        !useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth)){
        HdsTabs({ controller: this.tabsController }) {
          TabContent(){
            this.AdaptiveContent()
          }.tabBar(this.playBar())//.align(Alignment.Top)
        }
        .barOverlap(true)
        .vertical(false)
        .scrollable(false)
        .barPosition(BarPosition.End)
        // 批量操作模式下收起悬浮迷你条（悬浮样式默认高度 56vp；保持结构不变，
        // 避免 if/else 分支切换整树重建导致列表滚动位置丢失）
        .barHeight(appState.isBatchMode ? 0 : 56)
        .barFloatingStyle({
          barWidth: this.cappedBarWidth(),
          barBottomMargin: 28,
          systemMaterialEffect: {
            materialType: appState.materialType,
            materialLevel: appState.materialLevel
          },
          adaptToHandedness: true,
         // gradientMask: { maskColor: appConfig.maskColor },
        })
      }else{
        this.AdaptiveContent()
      }
    }
    .titleBar({
      content: this.titleBarOp,
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR, // 设置模糊类型
          blurEffectiveStartOffset: LengthMetrics.vp(0), // 动态样式线性过渡的起始位置
          blurEffectiveEndOffset: LengthMetrics.vp(80), // 动态样式线性过渡的终点位置
        },
        blurStrategy: BlurStrategy.ADAPTIVE,
        originalStyle: {
          backgroundStyle: { backgroundColor: '#00ffffff', maskExtraHeight: 0, blurRadius: 30 },
          contentStyle: {
            // 深浅模式切换时由 themeUtils 触发重渲染（HDS 不会自动刷新系统色）
            titleStyle: { mainTitleColor: themeUtils.textColor, subTitleColor: themeUtils.terTextColor },
            backIconStyle: { iconColor: themeUtils.textColor },
            menuStyle: {
              iconColor: themeUtils.textColor
            },
            subIconStyle: {
              iconColor: themeUtils.textColor
            }
          },
        },
        scrollEffectStyle: { backgroundStyle: { backgroundColor: '#00ffffff', maskExtraHeight: 0, blurRadius: 30 } },
        systemMaterialEffect: {
          materialType: appState.materialType,
          materialLevel: appState.materialLevel
        },
      },
      // 超宽横屏（手机横屏/车机屏）系统不绘制状态栏，标题栏不避让安全区直贴顶部，消除顶部空白带
      avoidLayoutSafeArea: this.avoidLayoutSafeArea && !appState.ultraWideLandscape,
    })
    .bindToScrollable(this.bindScrollers !== undefined && this.bindScrollers.length > 0 ?
      this.bindScrollers : (this.scroller ? [this.scroller] : []))
    .hideBackButton(this.isHideBackButton)
    .onTouch((event: TouchEvent): void => {
      this.handleTouch(event);
    })
    .onAreaChange((_old: Area, newArea: Area): void => {
      if (typeof newArea.width === 'number') {
        this.pageWidthVp = newArea.width;
      }
    })
    .backgroundColor($r('sys.color.background_secondary'))
    .width('100%')
    .height('100%')
    .transition(
      TransitionEffect.asymmetric(
        TransitionEffect.OPACITY,
        TransitionEffect.OPACITY
      ).animation({duration: 300, curve: Curve.Smooth})
    )
    // 进场系统转场：PC 用 EXPLODE 中心缩放，手机保持 DEFAULT（等同未设置）；
    // 内嵌 tab 页非路由节点，恒 DEFAULT
    .systemTransition(this.embedded ? NavigationSystemTransitionType.DEFAULT :
      (useSidebarLayout(appState.WidthBp, appState.screenWidth, appState.displayWidth) ?
        NavigationSystemTransitionType.EXPLODE : NavigationSystemTransitionType.DEFAULT))
    // PC pop 退场参数（仅 PcMainLayout 驱动；手机端恒为 1，绑定无效；内嵌实例恒 1 旁路）
    .scale({ x: this.embedded ? 1 : appState.pcNavExitScale, y: this.embedded ? 1 : appState.pcNavExitScale })
    .opacity(this.embedded ? 1 : appState.pcNavExitOpacity)
    .onBackPressed(() => {
      // 播放页覆盖层展开时，返回手势先收起播放页，再由页面自行处理返回
      if (playerAnim.isExpand || playerAnim.isAnimating) {
        PlayerExpandAnimController.collapse();
        return true;
      }
      return this.backPressed()
    })
    .dynamicHideTitleBar({
      hideBottomBuilder: this.isSearchBarScroller,
      mode: HideMode.SCROLL_UP_TO
    })
  }

  /** 底部悬浮栏宽度档位：按窗口宽钳制。
   *  HDS 档位边界为 440vp——窗口恰为 440vp 的宽设备会踩中 medium(480) 档，
   *  栏体比屏幕还宽导致左右溢出；预留左右各 15vp 边距（对齐 360vp 手机 330 档的留白）。 */
  private cappedBarWidth(): HdsBarWidthRangeOptions {
    const avail: number = appState.screenWidth > 0 ? appState.screenWidth - 30 : Number.MAX_VALUE;
    return {
      smallWidth: Math.min(330, avail),
      mediumWidth: Math.min(480, avail),
      largeWidth: Math.min(560, avail),
    };
  }

  /** 自适应内容容器：lg 断点限宽居中，保持手机端视觉宽度；其余断点铺满 */
  @Builder
  AdaptiveContent() {
    Column() {
      this.content()
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .constraintSize({ maxWidth: contentMaxWidthVp(appState.WidthBp) })
  }

  @Builder
  playBar(){
    // 测量容器：填充 HdsTabs tabbar 槽位，捕获真实槽位尺寸传给 PlayBar 做一镜到底锚点
    Column() {
      // 批量操作模式下移除迷你条内容（barHeight 收起后槽位为 0，避免内容溢出绘制）
      if (!appState.isBatchMode) {
        PlayBar({ isTwoPage: true, barSlotW: this.tabBarSlotW, barSlotH: this.tabBarSlotH })
          .offset({ x: -5 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onAreaChange((_old: Area, newArea: Area): void => {
      if (typeof newArea.width === 'number' && typeof newArea.height === 'number') {
        this.tabBarSlotW = newArea.width;
        this.tabBarSlotH = newArea.height;
      }
    })
  }
}

/**
 * 双击回顶部y轴偏移值
 * @param yOffset
 * @returns
 */
export function ScrollToTopYOffset(yOffset?: number){
  if (yOffset) {
    return -(appState.topRect + 66 + yOffset)
  }else{
    return -(appState.topRect + 66)
  }
}