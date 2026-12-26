import { MusicItem, LyricSource } from '../common/model/MediaTypes';
import { SearchResult, SupportMediaType } from '../common/model/SheetTypes';
import { Plugin } from '../plugin/Plugin';
import { pluginManager } from '../plugin/PluginManager';
import { MediaExtra, MediaExtraProperties } from '../core/MediaExtra';
import { MinDistance } from './MinDistance';


/** 某首歌上一次手动修改过的歌词搜索歌名/歌手 */
export interface LyricSearchOverride {
  title: string;
  artist: string;
}

/**
 * 歌词音源搜索工具：按用户选定的插件（或「自动」）为歌曲搜索并匹配歌词
 */
export class LyricSearch {
  /** 「自动」音源：按原有逻辑遍历支持歌词搜索的插件自动匹配 */
  static readonly AUTO_SOURCE: string = '自动';

  /** 每首歌手动修改后的歌名/歌手记忆（按歌曲身份，切歌后互不影响） */
  private static overrides: Map<string, LyricSearchOverride> = new Map<string, LyricSearchOverride>();

  /** 可作为歌词音源的插件（已启用、支持 getLyric，按用户配置顺序） */
  static lyricSourcePlugins(): Array<Plugin> {
    return pluginManager.getSortedPluginsWithAbility('getLyric');
  }

  /** 读取某首歌上一次手动修改的歌名/歌手；未修改过返回 null */
  static savedOverride(item: MusicItem): LyricSearchOverride | null {
    const saved = LyricSearch.overrides.get(LyricSearch.songKey(item));
    return saved ?? null;
  }

  /** 记忆某首歌手动修改的歌名/歌手；改回与歌曲原始信息一致时清除记忆 */
  static saveOverride(item: MusicItem, title: string, artist: string): void {
    const key = LyricSearch.songKey(item);
    const t = title.trim();
    const a = artist.trim();
    if (t === item.title && a === item.artist) {
      LyricSearch.overrides.delete(key);
      return;
    }
    const value: LyricSearchOverride = { title: t, artist: a };
    LyricSearch.overrides.set(key, value);
  }

  /** 歌曲身份键：优先 platform + id，缺失 id 时退回 platform + 原始歌名/歌手 */
  private static songKey(item: MusicItem): string {
    if (item.id.length > 0) {
      return item.platform + '\u0001' + item.id;
    }
    return item.platform + '\u0001' + item.title + '\u0001' + item.artist;
  }

  /** 按弹窗选择的音源名搜索歌词：AUTO_SOURCE 走自动跨插件匹配，否则从指定插件匹配；
   *  searchTitle / searchArtist 为弹窗内自动填入且可手动修改的搜索歌名与歌手（为空时回退原歌曲字段） */
  static async searchLyric(item: MusicItem, pluginName: string, searchTitle?: string,
    searchArtist?: string): Promise<LyricSource | null> {
    const title = LyricSearch.resolveTitle(item, searchTitle);
    const artist = LyricSearch.resolveArtist(item, searchArtist);
    const edited = LyricSearch.isEdited(item, title, artist);
    if (pluginName === LyricSearch.AUTO_SOURCE) {
      return LyricSearch.searchLyricAuto(item, title, artist, edited);
    }
    const plugin = pluginManager.getByName(pluginName);
    if (plugin === null) {
      return null;
    }
    return LyricSearch.searchLyricFromPlugin(item, plugin, title, artist, edited);
  }

  /** 自动匹配：未修改时沿用原逻辑（遍历支持歌词搜索的插件、跳过来源插件、歌词搜索取前 2 条）；
   *  手动修改歌名/歌手后，优先按修改后的输入搜索（包含来源插件、歌词/音乐搜索扩大候选、标题兜底） */
  static async searchLyricAuto(item: MusicItem, title: string, artist: string,
    edited: boolean): Promise<LyricSource | null> {
    const keyword = LyricSearch.lyricKeyword(item, title, artist, edited);
    const plugins = pluginManager.getSearchablePlugins(SupportMediaType.Lyric);
    const lyricLimit = edited ? LyricSearch.EDITED_LYRIC_LIMIT : 2;

    let best: MusicItem | null = null;
    let targetPlugin: Plugin | null = null;
    let distance = Number.POSITIVE_INFINITY;

    for (const plugin of plugins) {
      if (!edited && plugin.name === item.platform) {
        continue;
      }
      let candidates = await LyricSearch.searchCandidates(plugin, keyword, SupportMediaType.Lyric, lyricLimit);
      if (edited) {
        candidates = await LyricSearch.searchEditedFallback(plugin, title, artist, candidates);
      }
      for (const cand of candidates) {
        if (LyricSearch.isExactMatch(cand, title, artist)) {
          return LyricSearch.tryGetLyric(item, cand, plugin);
        }
        const dist = LyricSearch.titleArtistDistance(cand, title, artist);
        if (dist < distance) {
          distance = dist;
          best = cand;
          targetPlugin = plugin;
        }
      }
    }

    if (best !== null && targetPlugin !== null) {
      return LyricSearch.tryGetLyric(item, best, targetPlugin);
    }
    return null;
  }

  /** 从指定插件为歌曲匹配歌词：
   *  - 未修改且歌曲来自该插件时，直接拉取该歌曲歌词；
   *  - 手动修改歌名/歌手后，即使歌曲来自该插件也按修改后的输入重新搜索匹配；
   *  - 否则先按歌词类型搜索；很多插件不实现歌词类型搜索（supportedSearchType 只有
   *    music 等）但其歌曲详情带歌词，此时退回音乐搜索（关键词 标题+歌手），
   *    再对匹配歌曲取歌词。
   *  匹配成功后把匹配项写入原歌曲的 associatedLrc 附加属性，使原歌曲后续 getLyric 命中。
   *  未找到返回 null。 */
  static async searchLyricFromPlugin(item: MusicItem, plugin: Plugin, title: string,
    artist: string, edited: boolean): Promise<LyricSource | null> {
    if (!edited && plugin.name === item.platform) {
      try {
        return await plugin.methods.getLyric(item);
      } catch (e) {
        return null;
      }
    }

    const keyword = LyricSearch.lyricKeyword(item, title, artist, edited);
    const lyricLimit = edited ? LyricSearch.EDITED_LYRIC_LIMIT : 2;
    let candidates = await LyricSearch.searchCandidates(plugin, keyword, SupportMediaType.Lyric, lyricLimit);
    if (edited) {
      candidates = await LyricSearch.searchEditedFallback(plugin, title, artist, candidates);
    } else if (candidates.length === 0) {
      const musicKeyword = artist.length > 0 ? title + ' ' + artist : title;
      candidates = await LyricSearch.searchCandidates(plugin, musicKeyword, SupportMediaType.Music, 5);
    }

    const best = LyricSearch.matchBest(title, artist, candidates);
    if (best === null) {
      return null;
    }
    return LyricSearch.tryGetLyric(item, best, plugin);
  }

  /** 手动修改输入后的搜索兜底：歌词搜索无结果时回退音乐搜索，仍无结果再只用歌名搜一次 */
  private static async searchEditedFallback(plugin: Plugin, title: string, artist: string,
    lyricCandidates: Array<MusicItem>): Promise<Array<MusicItem>> {
    if (lyricCandidates.length > 0) {
      return lyricCandidates;
    }
    const combined = artist.length > 0 ? title + ' ' + artist : title;
    let candidates = await LyricSearch.searchCandidates(plugin, combined, SupportMediaType.Music,
      LyricSearch.EDITED_MUSIC_LIMIT);
    if (candidates.length > 0 || artist.length === 0) {
      return candidates;
    }
    candidates = await LyricSearch.searchCandidates(plugin, title, SupportMediaType.Music,
      LyricSearch.EDITED_MUSIC_LIMIT);
    return candidates;
  }

  private static readonly EDITED_LYRIC_LIMIT: number = 6;
  private static readonly EDITED_MUSIC_LIMIT: number = 8;

  /** 弹窗搜索歌名：去空白后为空则回退原歌曲标题 */
  private static resolveTitle(item: MusicItem, searchTitle?: string): string {
    const title = (searchTitle ?? '').trim();
    return title.length > 0 ? title : item.title;
  }

  /** 弹窗搜索歌手：去空白后为空则回退原歌曲歌手 */
  private static resolveArtist(item: MusicItem, searchArtist?: string): string {
    const artist = (searchArtist ?? '').trim();
    return artist.length > 0 ? artist : item.artist;
  }

  /** 是否手动修改过歌名或歌手 */
  private static isEdited(item: MusicItem, title: string, artist: string): boolean {
    return title !== item.title || artist !== item.artist;
  }

  /** 歌词类型搜索关键词：未修改时保持原逻辑（别名优先，否则歌名）；
   *  手动修改或改过歌名/歌手后按修改后的「歌名 歌手」组合搜索 */
  private static lyricKeyword(item: MusicItem, title: string, artist: string, edited: boolean): string {
    if (edited) {
      return artist.length > 0 ? title + ' ' + artist : title;
    }
    if (item.alias.length > 0) {
      return item.alias;
    }
    return title;
  }

  private static async searchCandidates(plugin: Plugin, keyword: string, type: SupportMediaType,
    limit: number): Promise<Array<MusicItem>> {
    let results: SearchResult | null = null;
    try {
      results = await plugin.methods.search(keyword, 1, type);
    } catch (e) {
      results = null;
    }
    if (results === null) {
      return [];
    }
    const data = type === SupportMediaType.Lyric ? results.lyricData : results.musicData;
    return data.slice(0, limit);
  }

  private static matchBest(title: string, artist: string, candidates: Array<MusicItem>): MusicItem | null {
    let best: MusicItem | null = null;
    let distance = Number.POSITIVE_INFINITY;
    for (const cand of candidates) {
      if (LyricSearch.isExactMatch(cand, title, artist)) {
        return cand;
      }
      const dist = LyricSearch.titleArtistDistance(cand, title, artist);
      if (dist < distance) {
        distance = dist;
        best = cand;
      }
    }
    return best;
  }

  private static isExactMatch(cand: MusicItem, title: string, artist: string): boolean {
    return cand.title === title && cand.artist === artist;
  }

  private static titleArtistDistance(cand: MusicItem, title: string, artist: string): number {
    return MinDistance.compute(cand.title, title) + MinDistance.compute(cand.artist, artist);
  }

  /** 对匹配歌曲拉取歌词；非空时把匹配项关联到原歌曲（associatedLrc） */
  private static async tryGetLyric(item: MusicItem, matched: MusicItem,
    plugin: Plugin): Promise<LyricSource | null> {
    try {
      const lyric = await plugin.methods.getLyric(matched);
      if (lyric !== null && !lyric.isEmpty()) {
        const patch = new MediaExtraProperties();
        patch.associatedLrc = matched.toPersistRecord();
        MediaExtra.patchMediaExtra(item, patch);
      }
      return lyric;
    } catch (e) {
      return null;
    }
  }
}
