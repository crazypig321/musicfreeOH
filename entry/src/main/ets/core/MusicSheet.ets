import { EventEmitter, EventListenerFn } from '../common/EventBus';
import { JsonUtil, JsonRecord } from '../utils/JsonUtil';
import {
  FAVORITE_SHEET_ID,
  FAVORITE_SHEET_TITLE,
  FAVORITE_SHEET_DESC,
  LOCAL_PLUGIN_PLATFORM,
  ResumeMode,
  SortType,
} from '../common/Consts';
import { SheetItem } from '../common/model/SheetTypes';
import { MusicItem } from '../common/model/MediaTypes';
import { SortedMusicList } from './SortedMusicList';
import { MusicSheetStorage } from './MusicSheetStorage';
import { appMeta } from './AppMeta';
import { appConfig } from './AppConfig';
import { CryptoUtil } from '../utils/CryptoUtil';
import { MediaUtils } from '../utils/MediaUtils';
import { Log } from '../utils/Log';

/** 歌单曲目更新事件 */
export class MusicListUpdatedEvent {
  sheetId: string = '';
  /** 'length' | 'resort' */
  updateType: string = '';
}

/** 歌单基本信息更新事件 */
export class SheetBasicUpdatedEvent {
  sheetId: string = '';
}

/** 歌单基本信息补丁（对应 RN Partial<Pick<...>>） */
export class SheetBasePatch {
  title: string | null = null;
  artist: string | null = null;
  coverImg: string | null = null;
  artwork: string | null = null;
  description: string | null = null;
  worksNum: number = -1;
  createAt: number = -1;
}

/** 歌单恢复结果统计（合并 / 新建 / 新增曲目数） */
export class SheetResumeResult {
  created: number = 0;
  merged: number = 0;
  musicAdded: number = 0;
}

/** 单个备份歌单的恢复落点（新建或合入已有歌单） */
class SheetRestoreTarget {
  summary: SheetItem = new SheetItem();
  sorted: SortedMusicList = new SortedMusicList([]);
  isNew: boolean = false;
  addedCount: number = 0;
  changed: boolean = false;
  sortType: SortType = SortType.None;
}

/** 歌单备份条目 */
export class SheetBackupEntry {
  sheet: SheetItem = new SheetItem();
  musicList: Array<MusicItem> = [];

  static fromRecord(rec: JsonRecord): SheetBackupEntry {
    const entry = new SheetBackupEntry();
    const sheetRec = JsonUtil.objToRecord(rec['sheet']);
    if (sheetRec !== null) {
      entry.sheet = SheetItem.fromRecord(sheetRec);
    }
    const listRaw = JsonUtil.objToRecordArray(rec['musicList']);
    if (listRaw !== null) {
      for (const it of listRaw) {
        entry.musicList.push(MusicItem.fromRecord(it));
      }
    }
    return entry;
  }

  toRecord(): JsonRecord {
    const arr: Array<JsonRecord> = [];
    for (const it of this.musicList) {
      arr.push(it.toPersistRecord());
    }
    const rec: JsonRecord = {
      'sheet': this.sheet.toRecord(),
      'musicList': arr,
    };
    return rec;
  }
}

export function backupEntriesFromRecord(raw: Object | null): Array<SheetBackupEntry> {
  const result: Array<SheetBackupEntry> = [];
  const arr = JsonUtil.objToRecordArray(raw);
  if (arr !== null) {
    for (const rec of arr) {
      result.push(SheetBackupEntry.fromRecord(rec));
    }
  }
  return result;
}

/**
 * 歌单管理（移植自 musicSheet/index.ts）
 */
export class MusicSheet {
  /** 默认歌单（我的收藏） */
  readonly defaultSheet: SheetItem = MusicSheet.createDefaultSheet();

  /** 所有歌单 */
  sheets: Array<SheetItem> = [];

  /** 收藏的歌单 */
  starredSheets: Array<SheetItem> = [];

  private musicListMap: Map<string, SortedMusicList> = new Map();
  private ee: EventEmitter = new EventEmitter();

  private static createDefaultSheet(): SheetItem {
    const s = new SheetItem();
    s.id = FAVORITE_SHEET_ID;
    s.platform = LOCAL_PLUGIN_PLATFORM;
    s.title = FAVORITE_SHEET_TITLE;
    s.description = FAVORITE_SHEET_DESC;
    s.worksNum = 0;
    return s;
  }

  setup(): Promise<void> {
    try {
      const allSheets = MusicSheetStorage.getSheets();
      if (allSheets === null) {
        throw new Error('sheets not exist');
      }
      let needRestore = false;
      if (allSheets.length === 0) {
        allSheets.push(MusicSheet.createDefaultSheet());
        needRestore = true;
      }
      if (allSheets[0].id !== this.defaultSheet.id) {
        let defaultSheetIndex = -1;
        for (let i = 0; i < allSheets.length; ++i) {
          if (allSheets[i].id === this.defaultSheet.id) {
            defaultSheetIndex = i;
            break;
          }
        }
        if (defaultSheetIndex === -1) {
          allSheets.unshift(MusicSheet.createDefaultSheet());
        } else {
          const removed = allSheets.splice(defaultSheetIndex, 1);
          allSheets.unshift(removed[0]);
        }
        needRestore = true;
      }
      if (needRestore) {
        MusicSheetStorage.setSheets(allSheets);
      }

      const needMigrate = appMeta.musicSheetVersion < 2;
      let worksNumChanged = false;
      let defaultBaseChanged = false;
      for (const sheet of allSheets) {
        // 默认歌单名称/简介以常量为准（历史数据迁移）
        if (sheet.id === FAVORITE_SHEET_ID &&
          (sheet.title !== FAVORITE_SHEET_TITLE || sheet.description !== FAVORITE_SHEET_DESC)) {
          sheet.title = FAVORITE_SHEET_TITLE;
          sheet.description = FAVORITE_SHEET_DESC;
          defaultBaseChanged = true;
        }
        const musicItems = MusicSheetStorage.getMusicList(sheet.id);
        const sortType = MusicSheetStorage.getSheetSortType(sheet.id);
        if (needMigrate && this.migrateItems(musicItems)) {
          MusicSheetStorage.setMusicList(sheet.id, musicItems);
        }
        this.musicListMap.set(sheet.id, new SortedMusicList(musicItems, sortType));
        if (sheet.worksNum !== musicItems.length) {
          sheet.worksNum = musicItems.length;
          worksNumChanged = true;
        }
      }
      if (needMigrate) {
        appMeta.setMusicSheetVersion(2);
      }
      if (worksNumChanged || defaultBaseChanged) {
        MusicSheetStorage.setSheets(allSheets);
      }
      this.sheets = allSheets;

      const starred = MusicSheetStorage.getStarredSheets();
      this.starredSheets = starred === null ? [] : starred;
    } catch (e) {
      // 首次初始化
      const fresh: Array<SheetItem> = [MusicSheet.createDefaultSheet()];
      MusicSheetStorage.setSheets(fresh);
      MusicSheetStorage.setMusicList(this.defaultSheet.id, []);
      this.sheets = fresh;
      this.musicListMap.set(this.defaultSheet.id, new SortedMusicList([], SortType.None));
      this.starredSheets = [];
      Log.info('MusicSheet: 初始化默认歌单');
    }
    return Promise.resolve();
  }

  /**
   * migrateV2：补齐缺失的 $timestamp/$sortIndex
   */
  private migrateItems(musicItems: Array<MusicItem>): boolean {
    let dirty = false;
    const now = Date.now();
    for (let index = 0; index < musicItems.length; ++index) {
      const it = musicItems[index];
      if (it.timeStamp === 0) {
        it.timeStamp = now;
        it.sortIndex = index;
        dirty = true;
      }
    }
    return dirty;
  }

  /** 新建歌单，返回歌单 id */
  addSheet(title: string): Promise<string> {
    const newSheetId = CryptoUtil.nanoid();
    const newSheet = new SheetItem();
    newSheet.id = newSheetId;
    newSheet.title = title;
    newSheet.platform = LOCAL_PLUGIN_PLATFORM;
    newSheet.createAt = Date.now();
    const newSheets: Array<SheetItem> = [this.sheets[0], newSheet].concat(this.sheets.slice(1));
    this.sheets = newSheets;
    MusicSheetStorage.setSheets(newSheets);
    MusicSheetStorage.setMusicList(newSheetId, []);

    const defaultSortType = MusicSheetStorage.sortTypeFromStr(appConfig.getMusicOrderInLocalSheet());
    if (defaultSortType !== SortType.None) {
      MusicSheetStorage.setSheetMeta(newSheetId, 'sort', defaultSortType);
    }
    this.musicListMap.set(newSheetId, new SortedMusicList([], defaultSortType));
    this.emitSheetBasicUpdated(newSheetId);
    return Promise.resolve(newSheetId);
  }

  /** 更新歌单基本信息 */
  updateMusicSheetBase(sheetId: string, patch: SheetBasePatch): void {
    const sheetIndex = this.findSheetIndex(sheetId);
    if (sheetIndex === -1) {
      return;
    }
    const target = this.sheets[sheetIndex];
    if (patch.title !== null) {
      target.title = patch.title;
    }
    if (patch.artist !== null) {
      target.artist = patch.artist;
    }
    if (patch.coverImg !== null) {
      target.coverImg = patch.coverImg;
    }
    if (patch.artwork !== null) {
      target.artwork = patch.artwork;
    }
    if (patch.description !== null) {
      target.description = patch.description;
    }
    if (patch.worksNum >= 0) {
      target.worksNum = patch.worksNum;
    }
    if (patch.createAt >= 0) {
      target.createAt = patch.createAt;
    }
    MusicSheetStorage.setSheets(this.sheets);
    this.emitSheetBasicUpdated(sheetId);
  }

  /** 删除歌单（不能删除默认歌单） */
  removeSheet(sheetId: string): Promise<void> {
    if (sheetId === this.defaultSheet.id) {
      return Promise.resolve();
    }
    const sheetIndex = this.findSheetIndex(sheetId);
    if (sheetIndex === -1) {
      return Promise.resolve();
    }
    this.sheets.splice(sheetIndex, 1);
    this.musicListMap.delete(sheetId);
    MusicSheetStorage.setSheets(this.sheets);
    MusicSheetStorage.removeMusicList(sheetId);
    this.emitMusicListUpdated(sheetId, 'length');
    this.emitSheetBasicUpdated(sheetId);
    return Promise.resolve();
  }

  /** 调整歌单顺序（orderedIds 为非默认歌单的新顺序；默认歌单固定首位，未列出的歌单按原顺序追加） */
  setSheetOrder(orderedIds: Array<string>): void {
    if (this.sheets.length === 0) {
      return;
    }
    const defaultSheet = this.sheets[0];
    const byId = new Map<string, SheetItem>();
    for (const s of this.sheets) {
      byId.set(s.id, s);
    }
    const newSheets: Array<SheetItem> = [defaultSheet];
    for (const id of orderedIds) {
      const s = byId.get(id);
      if (s !== undefined && s.id !== defaultSheet.id) {
        newSheets.push(s);
        byId.delete(id);
      }
    }
    for (const s of this.sheets) {
      if (s.id !== defaultSheet.id && byId.has(s.id)) {
        newSheets.push(s);
      }
    }
    this.sheets = newSheets;
    MusicSheetStorage.setSheets(newSheets);
    this.emitSheetBasicUpdated(defaultSheet.id);
  }

  /** 添加音乐到歌单 */
  addMusic(sheetId: string, musicItem: MusicItem | Array<MusicItem>): Promise<void> {
    const musicList = this.musicListMap.get(sheetId);
    if (musicList === undefined) {
      return Promise.resolve();
    }
    const now = Date.now();
    const rawItems: Array<MusicItem> = Array.isArray(musicItem) ? musicItem : [musicItem];
    const taggedItems: Array<MusicItem> = [];
    for (let index = 0; index < rawItems.length; ++index) {
      const it = rawItems[index].clone();
      it.timeStamp = now;
      it.sortIndex = rawItems.length - index;
      taggedItems.push(it);
    }
    const addedCount = musicList.add(taggedItems);
    if (addedCount === 0) {
      return Promise.resolve();
    }

    // 更新封面
    const sheet = this.findSheet(sheetId);
    if (sheet !== null && !sheet.coverImg.startsWith('file://')) {
      const first = musicList.at(0);
      const coverPatch = new SheetBasePatch();
      coverPatch.coverImg = first !== null ? first.artwork : '';
      this.updateMusicSheetBase(sheetId, coverPatch);
    }
    // 更新歌曲数
    if (sheet !== null && sheet.worksNum !== musicList.length) {
      const numPatch = new SheetBasePatch();
      numPatch.worksNum = musicList.length;
      this.updateMusicSheetBase(sheetId, numPatch);
    }

    MusicSheetStorage.setMusicList(sheetId, musicList.musicList);
    this.emitMusicListUpdated(sheetId, 'length');
    return Promise.resolve();
  }

  /** 按下标移除歌单内歌曲 */
  removeMusicByIndex(sheetId: string, indices: Array<number>): Promise<void> {
    const musicList = this.musicListMap.get(sheetId);
    if (musicList === undefined) {
      return Promise.resolve();
    }
    musicList.removeByIndex(indices);
    MusicSheetStorage.setMusicList(sheetId, musicList.musicList);
    this.emitMusicListUpdated(sheetId, 'length');
    const patch = new SheetBasePatch();
    patch.worksNum = musicList.length;
    this.applyCoverFollowPatch(sheetId, musicList, patch);
    this.updateMusicSheetBase(sheetId, patch);
    return Promise.resolve();
  }

  /** 移除歌单内歌曲 */
  removeMusic(sheetId: string, musicItems: Array<MusicItem>): Promise<void> {
    const musicList = this.musicListMap.get(sheetId);
    if (musicList === undefined) {
      return Promise.resolve();
    }
    musicList.remove(musicItems);
    MusicSheetStorage.setMusicList(sheetId, musicList.musicList);
    this.emitMusicListUpdated(sheetId, 'length');
    const patch = new SheetBasePatch();
    patch.worksNum = musicList.length;
    this.applyCoverFollowPatch(sheetId, musicList, patch);
    this.updateMusicSheetBase(sheetId, patch);
    return Promise.resolve();
  }

  /** 删除歌曲后让封面跟随剩余第一首（用户本地封面 file:// 不覆盖；清空时置空封面） */
  private applyCoverFollowPatch(sheetId: string, musicList: SortedMusicList, patch: SheetBasePatch): void {
    const sheet = this.findSheet(sheetId);
    if (sheet === null || sheet.coverImg.startsWith('file://')) {
      return;
    }
    const first = musicList.at(0);
    const nextCover = first !== null ? first.artwork : '';
    if (sheet.coverImg !== nextCover) {
      patch.coverImg = nextCover;
    }
  }

  /** 备份所有歌单 */
  backupSheets(): Array<SheetBackupEntry> {
    const result: Array<SheetBackupEntry> = [];
    for (const sheet of this.sheets) {
      const entry = new SheetBackupEntry();
      entry.sheet = sheet;
      const ml = this.musicListMap.get(sheet.id);
      entry.musicList = ml !== undefined ? ml.musicList.slice() : [];
      result.push(entry);
    }
    return result;
  }

  /** 恢复歌单：按备份原 id 优先、唯一同名兜底合入已有歌单（沿用原 id 防重复恢复越恢复越多），
   *  其余新建（尽量沿用原 id）；全部落点先纯计算再按「歌单 store → 索引」写盘，失败按原字节回滚；
   *  返回新建 / 合并数量供调用方提示 */
  resumeSheets(sheets: Array<SheetBackupEntry>, _resumeMode: ResumeMode): Promise<SheetResumeResult> {
    try {
      return Promise.resolve(this.restoreSheetsAtomic(sheets.slice()));
    } catch (e) {
      const err = e instanceof Error ? e : new Error('恢复歌单失败');
      return Promise.reject(err);
    }
  }

  private restoreSheetsAtomic(backupList: Array<SheetBackupEntry>): SheetResumeResult {
    const result = new SheetResumeResult();
    const now = Date.now();
    const existing: Array<SheetItem> = this.sheets.slice();

    // 1. 认领已有歌单：第一轮按备份原 id，第二轮按唯一同名（已认领的不再参与，避免按名字抢占）
    const claimedByEntry: Map<SheetBackupEntry, SheetItem> = new Map<SheetBackupEntry, SheetItem>();
    const claimedIds: Set<string> = new Set<string>();
    for (const entry of backupList) {
      const entryId = entry.sheet.id;
      if (entryId.length === 0) {
        continue;
      }
      for (const ex of existing) {
        if (ex.id === entryId && !claimedIds.has(ex.id)) {
          claimedByEntry.set(entry, ex);
          claimedIds.add(ex.id);
          break;
        }
      }
    }
    for (const entry of backupList) {
      if (claimedByEntry.has(entry)) {
        continue;
      }
      const title = entry.sheet.title.trim();
      if (title.length === 0) {
        continue;
      }
      let matched: SheetItem | null = null;
      let sameTitleCount = 0;
      for (const ex of existing) {
        if (claimedIds.has(ex.id)) {
          continue;
        }
        if (ex.title.trim() === title) {
          matched = ex;
          sameTitleCount++;
        }
      }
      if (sameTitleCount === 1 && matched !== null) {
        claimedByEntry.set(entry, matched);
        claimedIds.add(matched.id);
      }
    }

    // 2. 落点规划：合入的构造合并后的新列表（不修改现有内存态），新建的尽量沿用原 id
    const usedIds: Set<string> = new Set<string>();
    for (const ex of existing) {
      usedIds.add(ex.id);
    }
    const targets: Array<SheetRestoreTarget> = [];
    for (const entry of backupList) {
      const claimed = claimedByEntry.get(entry);
      if (claimed !== undefined) {
        const currentList = this.musicListMap.get(claimed.id);
        const baseItems: Array<MusicItem> = currentList !== undefined ? currentList.musicList.slice() : [];
        const baseSortType = currentList !== undefined ? currentList.currentSortType : SortType.None;
        const sorted = new SortedMusicList(baseItems, baseSortType);
        const added = sorted.add(MusicSheet.tagRestoreItems(entry.musicList, now));
        const summary = MusicSheet.cloneSheetItem(claimed);
        summary.worksNum = sorted.length;
        const first = sorted.at(0);
        if (!summary.coverImg.startsWith('file://') && first !== null) {
          summary.coverImg = first.artwork;
        }
        const target = new SheetRestoreTarget();
        target.summary = summary;
        target.sorted = sorted;
        target.isNew = false;
        target.addedCount = added;
        target.changed = added > 0;
        targets.push(target);
        result.merged++;
        result.musicAdded += added;
        continue;
      }
      // 新建歌单
      const newId = this.pickRestoreSheetId(entry.sheet.id, usedIds);
      usedIds.add(newId);
      const defaultSortType =
        MusicSheetStorage.sortTypeFromStr(appConfig.getMusicOrderInLocalSheet());
      const sorted = new SortedMusicList([], defaultSortType);
      const added = sorted.add(MusicSheet.tagRestoreItems(entry.musicList, now));
      const summary = new SheetItem();
      summary.id = newId;
      summary.platform = LOCAL_PLUGIN_PLATFORM;
      summary.title = entry.sheet.title;
      summary.description = entry.sheet.description;
      summary.createAt = entry.sheet.createAt > 0 ? entry.sheet.createAt : now;
      summary.worksNum = sorted.length;
      const first = sorted.at(0);
      summary.coverImg = first !== null ? first.artwork : '';
      const target = new SheetRestoreTarget();
      target.summary = summary;
      target.sorted = sorted;
      target.isNew = true;
      target.addedCount = added;
      target.changed = true;
      target.sortType = defaultSortType;
      targets.push(target);
      result.created++;
      result.musicAdded += added;
    }

    // 3. 组装新歌单列表：默认歌单居首 → 新建块（备份顺序）→ 其余现有歌单
    const updatedById: Map<string, SheetRestoreTarget> = new Map<string, SheetRestoreTarget>();
    for (const target of targets) {
      updatedById.set(target.summary.id, target);
    }
    const nextSheets: Array<SheetItem> = [];
    let defaultExisting: SheetItem | null = null;
    for (const ex of existing) {
      if (ex.id === this.defaultSheet.id) {
        defaultExisting = ex;
        break;
      }
    }
    if (defaultExisting !== null) {
      const defaultTarget = updatedById.get(defaultExisting.id);
      nextSheets.push(defaultTarget !== undefined ? defaultTarget.summary : defaultExisting);
    } else {
      nextSheets.push(MusicSheet.cloneSheetItem(this.defaultSheet));
    }
    for (const target of targets) {
      if (target.isNew) {
        nextSheets.push(target.summary);
      }
    }
    for (const ex of existing) {
      if (ex.id === this.defaultSheet.id) {
        continue;
      }
      const target = updatedById.get(ex.id);
      nextSheets.push(target !== undefined ? target.summary : ex);
    }

    // 4. 原子写盘：先快照受影响 store 原字节，写歌单数据再写索引（提交点），失败整体回滚
    const snapshots: Record<string, Record<string, string>> = {};
    snapshots['music-sheets'] = MusicSheetStorage.exportStoreData('music-sheets');
    const touchedIds: Array<string> = [];
    for (const target of targets) {
      if (!target.changed && !target.isNew) {
        continue;
      }
      touchedIds.push(target.summary.id);
      snapshots[target.summary.id] = MusicSheetStorage.exportStoreData(target.summary.id);
    }
    try {
      for (const target of targets) {
        if (!target.changed && !target.isNew) {
          continue;
        }
        if (target.isNew) {
          // 复用 id 时清掉可能残留的孤儿数据与排序元信息
          MusicSheetStorage.removeMusicList(target.summary.id);
        }
        MusicSheetStorage.setMusicList(target.summary.id, target.sorted.musicList);
        if (target.isNew && target.sortType !== SortType.None) {
          MusicSheetStorage.setSheetMeta(target.summary.id, 'sort', target.sortType);
        }
      }
      MusicSheetStorage.setSheets(nextSheets);
    } catch (e) {
      for (const key of Object.keys(snapshots)) {
        try {
          MusicSheetStorage.importStoreData(key, snapshots[key]);
        } catch (rollbackErr) {
          // 回滚失败已无从补救，保留原始异常
        }
      }
      throw e instanceof Error ? e : new Error('恢复歌单失败');
    }

    // 5. 提交内存态并通知 UI
    this.sheets = nextSheets;
    for (const target of targets) {
      if (!target.changed && !target.isNew) {
        continue;
      }
      this.musicListMap.set(target.summary.id, target.sorted);
      this.emitMusicListUpdated(target.summary.id, 'length');
      this.emitSheetBasicUpdated(target.summary.id);
    }
    return result;
  }

  /** 新建歌单 id：备份原 id 格式安全且未被占用时沿用，否则生成新 id（循环避让已占用） */
  private pickRestoreSheetId(preferred: string, usedIds: Set<string>): string {
    const reusable = /^[A-Za-z0-9_-]{1,64}$/.test(preferred);
    if (reusable && !usedIds.has(preferred)) {
      return preferred;
    }
    let id = CryptoUtil.nanoid();
    while (usedIds.has(id)) {
      id = CryptoUtil.nanoid();
    }
    return id;
  }

  private static cloneSheetItem(s: SheetItem): SheetItem {
    const copy = new SheetItem();
    copy.id = s.id;
    copy.platform = s.platform;
    copy.title = s.title;
    copy.artist = s.artist;
    copy.coverImg = s.coverImg;
    copy.artwork = s.artwork;
    copy.description = s.description;
    copy.worksNum = s.worksNum;
    copy.createAt = s.createAt;
    copy.extras = JsonUtil.cloneRecord(s.extras);
    return copy;
  }

  private static tagRestoreItems(rawItems: Array<MusicItem>, now: number): Array<MusicItem> {
    const tagged: Array<MusicItem> = [];
    for (let index = 0; index < rawItems.length; ++index) {
      const it = rawItems[index].clone();
      it.timeStamp = now;
      it.sortIndex = rawItems.length - index;
      tagged.push(it);
    }
    return tagged;
  }

  /** 在全部歌单中查找同曲目的封面（本地音乐重建封面回填用）；优先网络封面，未找到返回空串 */
  findArtworkEverywhere(target: MusicItem): string {
    let fileFallback = '';
    for (const sheet of this.sheets) {
      const ml = this.musicListMap.get(sheet.id);
      if (ml === undefined) {
        continue;
      }
      const list = ml.musicList;
      for (let i = 0; i < list.length; ++i) {
        const it = list[i];
        if (!MediaUtils.isSameMediaItem(it, target) || it.artwork.length === 0) {
          continue;
        }
        if (!it.artwork.startsWith('file://')) {
          return it.artwork;
        }
        if (fileFallback.length === 0) {
          fileFallback = it.artwork;
        }
      }
    }
    return fileFallback;
  }

  /** 收藏歌单 */
  starMusicSheet(musicSheet: SheetItem): void {
    this.starredSheets = [musicSheet].concat(this.starredSheets);
    MusicSheetStorage.setStarredSheets(this.starredSheets);
    this.emitSheetBasicUpdated(musicSheet.id);
  }

  /** 取消收藏歌单 */
  unstarMusicSheet(musicSheet: SheetItem): void {
    const next: Array<SheetItem> = [];
    for (const it of this.starredSheets) {
      if (it.id === musicSheet.id && it.platform === musicSheet.platform) {
        continue;
      }
      next.push(it);
    }
    this.starredSheets = next;
    MusicSheetStorage.setStarredSheets(this.starredSheets);
    this.emitSheetBasicUpdated(musicSheet.id);
  }

  /** 获取歌单的排序歌曲列表 */
  getSortedMusicListBySheetId(sheetId: string): SortedMusicList {
    const ml = this.musicListMap.get(sheetId);
    if (ml !== undefined) {
      return ml;
    }
    return new SortedMusicList([], SortType.None);
  }

  /** 获取歌单曲目 */
  getMusicList(sheetId: string): Array<MusicItem> {
    return this.getSortedMusicListBySheetId(sheetId).musicList;
  }

  /** 设置歌单排序类型 */
  setSortType(sheetId: string, sortType: SortType): void {
    const musicList = this.musicListMap.get(sheetId);
    if (musicList === undefined) {
      return;
    }
    if (musicList.currentSortType === sortType) {
      return;
    }
    musicList.setSortType(sortType);
    MusicSheetStorage.setSheetMeta(sheetId, 'sort', sortType);
    this.emitMusicListUpdated(sheetId, 'resort');
  }

  /** 手动排序 */
  manualSort(sheetId: string, newMusicItems: Array<MusicItem>): void {
    const musicList = this.musicListMap.get(sheetId);
    if (musicList === undefined) {
      return;
    }
    musicList.manualSort(newMusicItems);
    MusicSheetStorage.setMusicList(sheetId, musicList.musicList);
    MusicSheetStorage.setSheetMeta(sheetId, 'sort', SortType.None);
    this.emitMusicListUpdated(sheetId, 'resort');
  }

  /** 替换所有歌单中匹配的歌曲（手动换源后持久化新音源），返回受影响的歌单数 */
  replaceMusicEverywhere(oldItem: MusicItem, newItem: MusicItem): number {
    let touched = 0;
    for (const sheet of this.sheets) {
      const ml = this.musicListMap.get(sheet.id);
      if (ml === undefined) {
        continue;
      }
      const list = ml.musicList;
      let changed = false;
      for (let i = 0; i < list.length; ++i) {
        if (MediaUtils.isSameMediaItem(list[i], oldItem)) {
          const replacement = newItem.clone();
          // 保留原条目的时间戳/排序，避免打乱歌单排序
          replacement.timeStamp = list[i].timeStamp;
          replacement.sortIndex = list[i].sortIndex;
          list[i] = replacement;
          changed = true;
        }
      }
      if (changed) {
        MusicSheetStorage.setMusicList(sheet.id, list);
        this.emitMusicListUpdated(sheet.id, 'length');
        touched++;
      }
    }
    return touched;
  }

  /** 读取歌单元信息 */
  getSheetMeta(sheetId: string, key: string): string | null {
    return MusicSheetStorage.getSheetMeta(sheetId, key);
  }

  onMusicListUpdated(cb: (sheetId: string, updateType: string) => void): void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof MusicListUpdatedEvent) {
        cb(payload.sheetId, payload.updateType);
      }
    };
    this.ee.on('UpdateMusicList', wrapper);
  }

  onSheetBasicUpdated(cb: (sheetId: string) => void): void {
    const wrapper: EventListenerFn = (payload?: Object) => {
      if (payload instanceof SheetBasicUpdatedEvent) {
        cb(payload.sheetId);
      }
    };
    this.ee.on('UpdateSheetBasic', wrapper);
  }

  private findSheetIndex(sheetId: string): number {
    for (let i = 0; i < this.sheets.length; ++i) {
      if (this.sheets[i].id === sheetId) {
        return i;
      }
    }
    return -1;
  }

  private findSheet(sheetId: string): SheetItem | null {
    const idx = this.findSheetIndex(sheetId);
    return idx === -1 ? null : this.sheets[idx];
  }

  private emitMusicListUpdated(sheetId: string, updateType: string): void {
    const ev = new MusicListUpdatedEvent();
    ev.sheetId = sheetId;
    ev.updateType = updateType;
    this.ee.emit('UpdateMusicList', ev);
  }

  private emitSheetBasicUpdated(sheetId: string): void {
    const ev = new SheetBasicUpdatedEvent();
    ev.sheetId = sheetId;
    this.ee.emit('UpdateSheetBasic', ev);
  }
}

export const musicSheet = new MusicSheet();

/** 从备份数据解析歌单列表（备份恢复入口用） */
export function parseSheetBackup(raw: string | null | undefined): Array<SheetBackupEntry> {
  if (raw === null || raw === undefined || raw.length === 0) {
    return [];
  }
  return backupEntriesFromRecord(JsonUtil.parseAny(raw));
}
