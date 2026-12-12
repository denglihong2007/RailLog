#!/usr/bin/env python3
"""离线生成站间轨道折线，写入 app/assets/db/rail_tracks.db。

输入：
  app/assets/db/routes.db        线路与车站里程表（决定站间对；km 只作诊断记录）
  app/assets/db/coordinates.csv  站点 WGS84 坐标（兜底）
  china.osm.pbf                  铁路网几何 + OSM 车站坐标（主源，--source pbf）
                                 或 Overpass API（--source overpass，调试用）

输出：
  app/assets/db/rail_tracks.db   tracks(route_name, from_station, to_station) →
                                 gzip(JSON([[lat,lon], ...]))，WGS84
                                 stations(station_name, latitude, longitude)
                                 —— 解析后的站坐标，App 侧优先用它标站

站间对的枚举必须与 App 侧 TripMapService.buildData 完全一致：同一线路内按
seq 排序，只保留能查到坐标的站点，相邻坐标相同者合并，然后相邻两站构成一段。
这样管线里的每一段都能在 App 侧被真实绘制到。

车站坐标以 coordinates.csv 为基线，OSM（railway=station/halt 节点）只就近校正它、
并补上它缺的站。OSM 坐标就是轨道上的点，能让折线端点与 App 标记的站位置一致；
但**不能**让 OSM 无条件优先——它的车站是按站名全局索引的，通用站名会撞到外省
的同名节点（实测会把错配段从 36 段放大到 135 段）。详见 from_sources 的说明。

用法（默认路径都锚在仓库里，从哪运行都一样）：
    # 只看会生成多少段，不读 PBF、不写文件
    python tools/osm_update/build_rail_tracks.py

    # 单线路试跑（首次读 PBF 约 20s；只算一小撮线路时配 --workers 1 最快）
    python tools/osm_update/build_rail_tracks.py --source pbf --route 京沪高速线 --apply

    # 全量（一般用 update.py 更省事，它会把最新数据先下好）
    python tools/osm_update/build_rail_tracks.py --source pbf --apply

    # 兜底：Overpass 在线取数（调试用，慢且受镜像影响）
    python tools/osm_update/build_rail_tracks.py --source overpass --route 宝成线 --apply
"""

from __future__ import annotations

import argparse
import gzip
import io
import json
import math
import multiprocessing
import os
import re
import sqlite3
import sys
import time
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, Iterator, List, Mapping, Optional, Sequence, Tuple

# 同目录平级 import：这样既能当脚本直接跑，也能被 unittest 当包发现。
MODULE_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(MODULE_DIR))

import rail_track_geometry as geo  # noqa: E402

TOOLS_DIR = MODULE_DIR.parent
REPO_ROOT = TOOLS_DIR.parent
DEFAULT_ROUTES_DB = REPO_ROOT / "app" / "assets" / "db" / "routes.db"
DEFAULT_COORDINATES = REPO_ROOT / "app" / "assets" / "db" / "coordinates.csv"
DEFAULT_OUT = REPO_ROOT / "app" / "assets" / "db" / "rail_tracks.db"
# 缓存留在 tools/.cache/ 下（1.7GB 的 PBF 已经在那儿），不跟着代码一起搬。
DEFAULT_CACHE = TOOLS_DIR / ".cache" / "rail_tracks"
# 一次性下载的全国 OSM 数据（1.7GB，不进 Git）。见 tools/.gitignore。
DEFAULT_PBF = DEFAULT_CACHE / "china.osm.pbf"
# 从 PBF 里抽出的车站坐标，2MB 左右：有了它，看计划就不必再读一遍 PBF。
OSM_STATIONS_CACHE = "osm_stations.json"
# 与之配套的坐标修正清单（消歧改了哪些站），同样只为省一次 PBF 重读。
OSM_STATION_FIXES_CACHE = "osm_station_fixes.json"

# OSM 车站坐标只在离 coordinates.csv 这么近时才覆盖它。见 from_sources 的说明：
# 站名是全局索引的，通用站名会撞到外省的同名节点，必须有个「不可能是同一个站」的
# 半径来兜住。30km 足够容纳真实的位置修正（实测最大 9.2km），又远小于任何跨市距离。
#
# 这条守卫只用于**线路消歧没给出结论**的站；被消歧验证过的坐标不受它约束——那正是
# 「CSV 错、OSM 对且相距上千公里」（新立屯）这类必须越过守卫的场景。
OSM_TRUST_RADIUS_KM = 30.0

# 线路消歧：候选坐标离本线路的 way 这么近，才认定「就是这个站」。
# 车站节点在 OSM 里通常是轨道旁的独立点（不在 way 的节点序列里），实测正确匹配的
# 距离在几百米内；5km 足以容纳站场尺度与几处测绘偏差，又远小于跨市距离。
LINE_SNAP_RADIUS_KM = 5.0

# 依次尝试的 Overpass 实例。overpass-api.de 在请求量大时会直接断开连接，
# 因此把实测更稳的镜像放在前面，失败后自动换下一个。
OVERPASS_ENDPOINTS = (
    "https://overpass.private.coffee/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://overpass-api.de/api/interpreter",
)
USER_AGENT = "RailLog-TrackBuilder/1.0 (railway geometry data pipeline)"

# bbox 量化到 0.05°，相邻区段共用同一次取数。
BBOX_QUANTUM = 0.05


def _utf8_stdout() -> None:
    """把 stdout/stderr 换成 UTF-8，中文进度才不会被控制台代码页吞掉。

    必须幂等：再包一层会把旧的那层丢掉，而 TextIOWrapper 被回收时会顺手关掉底层
    buffer，于是整个进程的 stdout 就废了（`lost sys.stdout`）。现在只有 main()
    调它；保留幂等是给脚本入口和测试用的。
    """
    for stream_name in ("stdout", "stderr"):
        stream = getattr(sys, stream_name)
        if not hasattr(stream, "buffer"):
            continue
        if (getattr(stream, "encoding", "") or "").lower().replace("-", "") == "utf8":
            continue  # 已经是 UTF-8（或已被本函数包过），不要再包
        setattr(
            sys,
            stream_name,
            io.TextIOWrapper(stream.buffer, encoding="utf-8", line_buffering=True),
        )


# --------------------------------------------------------------------------
# 站点坐标索引：逐字复刻 Dart 的 _stationKeys + StationCoordinateIndex
# --------------------------------------------------------------------------

_PAREN_SUFFIX_RE = re.compile(r"\s*\([^)]*\)\s*$")
_STATION_SUFFIX_RE = re.compile(r"(火车站|站)$")
_WHITESPACE_RE = re.compile(r"\s+")


# 车站节点的「本名」字段。改名后的站会把旧名留给别人：常平站的 old_name 是「东莞」，
# 与真正的东莞站分居广九线两端，两者都在同一个 key 下竞争时坐标会被带偏 18km。
# 有本名节点的 key 只在本名候选里挑，`alt_name`/`old_name` 只补本名缺口。
_PRIMARY_NAME_FIELDS = ("name", "name:zh")


def _append_candidate(
    bucket: Dict[str, List[Tuple[str, float, float]]],
    key: str,
    name: str,
    latitude: float,
    longitude: float,
) -> None:
    """按坐标去重地往同名候选表里追加一项。"""
    values = bucket.setdefault(key, [])
    if any(
        abs(latitude - item[1]) < 1e-6 and abs(longitude - item[2]) < 1e-6
        for item in values
    ):
        return
    values.append((name, latitude, longitude))


def _station_keys(value: str) -> List[str]:
    """与 Dart _stationKeys 完全一致：先给原始小写，再给归一化名。"""
    trimmed = value.strip().replace("（", "(").replace("）", ")")
    if not trimmed:
        return []
    keys = [trimmed.lower()]
    normalized = _PAREN_SUFFIX_RE.sub("", trimmed)
    normalized = _STATION_SUFFIX_RE.sub("", normalized)
    normalized = _WHITESPACE_RE.sub("", normalized).lower()
    if normalized:
        keys.append(normalized)
        # 客里表把「线路所」缩写成「所」：曹坊线路所 → 曹坊所。OSM 用全称，不补这个
        # 别名，这些所就一直缺坐标（整条联络线、甚至正线段都会被跳过）。
        if normalized.endswith("线路所"):
            keys.append(normalized[: -len("线路所")] + "所")
    return keys


# 城轨车站同样打 railway=station，但和本库的国铁车站不是一回事：成都地铁红牌楼站
# 与国铁红牌楼站相距 1.7km，两者都叫「红牌楼」，first-wins 会把国铁站画到地铁站上。
# 这些站既不在客里表里，也不该参与「同名车站」的竞争，一律不进候选。
_METRO_STATION_VALUES = ("subway", "light_rail", "monorail", "tram")


def _is_metro_station(tags: object) -> bool:
    """节点是否属于城市轨道（地铁/轻轨/单轨/有轨电车）而非国铁。"""
    return tags.get("subway") == "yes" or tags.get("station") in _METRO_STATION_VALUES


def _parse_csv_row(line: str) -> Optional[Tuple[str, float, float]]:
    """解析 coordinates.csv 的一行；站名里可能含逗号，与 Dart 一样从后往前找两个逗号。"""
    last = line.rfind(",")
    if last <= 0:
        return None
    second_last = line.rfind(",", 0, last)
    if second_last <= 0:
        return None
    name = line[:second_last].strip()
    if not name:
        return None
    try:
        latitude = float(line[second_last + 1 : last].strip())
        longitude = float(line[last + 1 :].strip())
    except ValueError:
        return None
    return name, latitude, longitude


class StationCoordinateIndex:
    """对应 Dart 的 StationCoordinateIndex：putIfAbsent 索引 + find 双键回退。"""

    def __init__(self) -> None:
        self._coordinates: Dict[str, geo.Coord] = {}

    def seed(self, name: str, latitude: float, longitude: float) -> None:
        """写入一个站名坐标，已存在则不改（putIfAbsent）。

        「先写入的源优先」正是坐标优先级机制：OSM 先 seed，CSV 随后只能补空缺。
        """
        for key in _station_keys(name):
            self._coordinates.setdefault(key, (latitude, longitude))

    @classmethod
    def from_csv(cls, path: Path) -> "StationCoordinateIndex":
        return cls._with_csv(cls(), path)

    @classmethod
    def from_sources(
        cls,
        osm_stations: Mapping[str, Tuple[str, float, float]],
        csv_path: Path,
        verified: Optional[Mapping[str, Tuple[str, float, float]]] = None,
    ) -> "StationCoordinateIndex":
        """coordinates.csv 为基线，OSM 车站坐标就近校正 + 补缺。

        不能简单地「OSM 优先」：OSM 的 station/halt 节点是按站名全局索引的，而
        「莲塘」「康庄」「双桥」「大厂」「安定」这类通用站名在全国有几十个同名
        节点，first-wins 会稳定地挑到外省那一个。实测这么做会把护栏拦下的错配段
        从 36 段放大到 135 段——覆盖率 92.9% 只说明「查得到」，不说明「查得对」。

        所以 OSM 只在两种情况下被采信：

        * CSV 没有这个站 → 直接用 OSM（这正是我们要补的那 129 个站）；
        * CSV 有，且 OSM 的值在 [OSM_TRUST_RADIUS_KM] 之内 → 当作把车站挪到轨道
          上的微调（实测 沧州西 就靠这个修正了 9.2km 的偏差）。

        超出半径的一律保留 CSV：宁可留着一个已知的小偏差，也不能把车站瞬移到
        上千公里外。

        [verified] 是例外，也是唯一能越过那条半径的来源：它由
        [disambiguate_stations] 按线路几何确认过（正确的坐标必然紧邻本线路的
        way），比 CSV 和 first-wins 的 OSM 都可靠。CSV 错、OSM 对、两者相距上千
        公里的站（新立屯）只能靠它救回来。
        """
        index = cls.from_csv(csv_path)
        verified_keys: set = set()
        for name, latitude, longitude in (verified or {}).values():
            for key in _station_keys(name):
                index._coordinates[key] = (latitude, longitude)
                verified_keys.add(key)
        for name, latitude, longitude in osm_stations.values():
            coordinate = (latitude, longitude)
            for key in _station_keys(name):
                if key in verified_keys:
                    continue  # 已验证的站不被 first-wins 的同名节点覆盖
                existing = index._coordinates.get(key)
                if existing is None or geo.haversine_km(existing, coordinate) <= OSM_TRUST_RADIUS_KM:
                    index._coordinates[key] = coordinate
        return index

    @classmethod
    def _with_csv(cls, index: "StationCoordinateIndex", path: Path) -> "StationCoordinateIndex":
        # coordinates.csv 带 UTF-8 BOM。
        for line in path.read_text(encoding="utf-8-sig").splitlines()[1:]:
            row = _parse_csv_row(line)
            if row is not None:
                index.seed(*row)
        return index

    def find(self, station: str) -> Optional[geo.Coord]:
        for key in _station_keys(station):
            coordinate = self._coordinates.get(key)
            if coordinate is not None:
                return coordinate
        return None

    def get(self, key: str) -> Optional[geo.Coord]:
        """按归一化键直接取坐标（键由 [_station_keys] 生成）。"""
        return self._coordinates.get(key)

    def remove(self, name: str) -> None:
        """删掉一个站的坐标，连同它在索引里的其他写法。

        舍去不可信坐标时用：索引是 name-keyed 的，删的是这个站名在全国的那一个
        值。被删的站随后在 [enumerate_legs] 里等同「没有坐标」，前后两站自动桥接。

        不能只删 [name] 自己那几个键：同一个站可能以多种写法进了索引（CSV 一行
        「永乐」、OSM 一个节点叫「永乐站」，或同一节点的 alt_name），归一化后是
        同一个站，留着别的写法就会把坐标顶回来、这个站其实没被舍去。
        """
        keys = _station_keys(name)
        if not keys:
            return
        normalized = keys[-1]
        for key in [k for k in self._coordinates if normalized in _station_keys(k)]:
            del self._coordinates[key]

    def __len__(self) -> int:
        return len(self._coordinates)


# --------------------------------------------------------------------------
# 枚举站间对
# --------------------------------------------------------------------------


@dataclass
class Leg:
    route_name: str
    from_station: str
    to_station: str
    start: geo.Coord
    end: geo.Coord
    mileage_km: Optional[float]
    profile: str
    suspect_reason: Optional[str] = None

    def key(self) -> Tuple[str, str, str]:
        return (self.route_name, self.from_station, self.to_station)


@dataclass
class EnumerationStats:
    route_count: int = 0
    station_rows: int = 0
    located_stations: int = 0
    missing_station_rows: int = 0
    collided_pairs: int = 0
    suspect_legs: int = 0
    legs: List[Leg] = field(default_factory=list)
    # 截断前的段数。[legs] 被 --limit 截断后，它是唯一还记得「全量有多少段」的地方。
    legs_total: int = 0

    def profile_counts(self) -> Dict[str, int]:
        counts = {geo.HSR: 0, geo.CONVENTIONAL: 0}
        for leg in self.legs:
            counts[leg.profile] = counts.get(leg.profile, 0) + 1
        return counts


def _pick_routes(connection: sqlite3.Connection) -> List[Tuple[str, int]]:
    """线路名 → line_id，按线路名排序。

    新线路库（`lines` / `line_stations`）一条线只有一行，line_name 不重复；
    万一出现同名行，取站点最多的那条——站点少的通常是只录了端点或一段区间的
    残本。同名且站数也相同时取 line_id 小的，保证结果稳定。App 侧也以线路名
    为键，这里的取舍与它保持一致。
    """
    rows = connection.execute(
        """
        SELECT l.line_id, l.line_name, COUNT(ls.seq)
        FROM lines l
        LEFT JOIN line_stations ls ON ls.line_id = l.line_id
        GROUP BY l.line_id
        """
    ).fetchall()

    best: Dict[str, Tuple[Tuple[int, int], int]] = {}
    for line_id, line_name, station_count in rows:
        sort_key = (int(station_count or 0), -int(line_id))
        current = best.get(line_name)
        if current is None or sort_key > current[0]:
            best[line_name] = (sort_key, int(line_id))
    return sorted((line_name, entry[1]) for line_name, entry in best.items())


def _leg_mileage(
    from_mileage: Optional[float], to_mileage: Optional[float]
) -> Optional[float]:
    """两站里程桩之差；任一端缺失或不是正里程时返回 None。

    [enumerate_legs] 与 [discard_implausible_station_coordinates] 必须用同一套算法，
    否则「哪段被判异常」和「据此舍去哪一站」会指向不同的段。
    """
    if from_mileage is None or to_mileage is None:
        return None
    mileage = abs(float(to_mileage) - float(from_mileage))
    return mileage if mileage > 0 else None


def enumerate_legs(
    routes_db: Path,
    coordinates: StationCoordinateIndex,
    route_filter: Optional[Sequence[str]] = None,
    limit: Optional[int] = None,
) -> EnumerationStats:
    stats = EnumerationStats()
    connection = sqlite3.connect(f"file:{routes_db}?mode=ro", uri=True)
    try:
        wanted = {geo.route_key(name) for name in route_filter} if route_filter else None

        for route_name, line_id in _pick_routes(connection):
            if wanted is not None and geo.route_key(route_name) not in wanted:
                continue
            stats.route_count += 1

            rows = connection.execute(
                """
                SELECT seq, station, km
                FROM line_stations WHERE line_id = ?
                ORDER BY seq
                """,
                (line_id,),
            ).fetchall()
            stats.station_rows += len(rows)

            # 与 App 侧一致：先按 seq 排序，剔除查不到坐标的站，
            # 再合并相邻的同坐标站（同一地点两个站名会塌成一个）。
            located: List[Tuple[str, geo.Coord, Optional[float]]] = []
            for _, station_name, mileage in rows:
                coordinate = coordinates.find(station_name)
                if coordinate is None:
                    stats.missing_station_rows += 1
                    continue
                if located and located[-1][1] == coordinate:
                    stats.collided_pairs += 1
                    continue
                located.append((station_name, coordinate, mileage))
            stats.located_stations += len(located)

            profile = geo.infer_profile(route_name)
            for index in range(len(located) - 1):
                from_name, start, from_mileage = located[index]
                to_name, end, to_mileage = located[index + 1]
                mileage = _leg_mileage(from_mileage, to_mileage)
                suspect = geo.suspect_leg_reason(start, end, mileage)
                if suspect is not None:
                    stats.suspect_legs += 1
                stats.legs.append(
                    Leg(
                        route_name=route_name,
                        from_station=from_name,
                        to_station=to_name,
                        start=start,
                        end=end,
                        mileage_km=mileage,
                        profile=profile,
                        suspect_reason=suspect,
                    )
                )
    finally:
        connection.close()

    stats.legs_total = len(stats.legs)
    if limit is not None:
        stats.legs = stats.legs[:limit]
    return stats


# --------------------------------------------------------------------------
# 铁路数据取数
# --------------------------------------------------------------------------


@dataclass
class CachedWay:
    is_hsr: bool
    is_conventional: bool
    coords: List[geo.Coord]
    # OSM 的 way 名（`name`/`name:zh`），绝大多数中国铁路正线都带，且就是客里表里的
    # 线路名。**哪条 way 属于这条线路**完全靠它判定——见 `preferred_for`，这是选路
    # 的主证据。
    name: Optional[str] = None
    # 已废弃/停用但几何还在的铁路（`railway=abandoned/disused`）。这类 way 只可能作为
    # 「同名旧线」被 `rail_data_for_leg` 收进来当连接线，永远不算目标线（见
    # [geo.is_deprecated_rail] 的说明）。
    deprecated: bool = False
    # 由 name 归一化出来的线路匹配键（见 [geo.line_match_key]），建网格时算一次。
    line_key: Optional[str] = field(init=False, default=None)
    # 匹配键再去掉速度等级词（见 [geo.line_base_key]），用来容忍 2.6.1 删掉等级词的改名。
    base_key: Optional[str] = field(init=False, default=None)

    def __post_init__(self) -> None:
        self.line_key = geo.line_match_key(self.name) if self.name else None
        self.base_key = geo.line_base_key(self.name) if self.name else None

    def preferred_for(
        self, profile: str, matched: bool = False, *, tags_fallback: bool = True
    ) -> bool:
        """这条 way 算不算「目标线」。

        名字对得上本线（`matched`，由 [line_matches] 判定）就是最具体的证据，两侧都认。
        名字对不上时才看 `tags_fallback`：

        高铁侧可以认 `highspeed`/`maxspeed`：那是映射者主动打的，是证据，而且站场附近的
        正线常常没有 name，只认名字会把它们全丢掉。所以**整条腿在走廊里一条同名 way
        都没有**时，高铁腿退回标签。

        但走廊里只要有一条同名 way（`tags_fallback=False`），高铁侧也不再认标签：名字
        对上了，目标线就是确定的，再把并行的另一条带 highspeed 标签的线拉进偏好集，
        只会让两边的 `preferred_ratio` 一起刷到 1.0，选路又得靠里程来分辨——而里程正是
        这段要撤掉的东西。实测徐兰高速线 渭南北→临潼东 的回头支线就是借大西高速线
        的大半段刷出高 ratio 的。

        普速侧**不能**认标签——`_is_conventional_way` 的规则是「没打高铁标签就算普速」，
        于是站场股道、无名联络线、乃至真正的其他普速线全在同一个默认桶里，那个桶的
        `preferred_ratio` 说明不了任何事，却拿到最高优先级（实测宁蓉线宁渝段因此被画到
        并行的宁西线上：沪蓉线与宁西线都在走廊里，普速那一桶的 ratio 1.00 让错误的那条
        胜出）。
        """
        # 废弃旧线只当连接线，名字再像也不算本线。
        if self.deprecated:
            return False
        # 站线（两者皆假）不属于任何线路，名字再像也不算。
        if not (self.is_hsr or self.is_conventional):
            return False
        if profile == geo.ALL:
            return True
        if matched:
            return True
        return tags_fallback and profile == geo.HSR and self.is_hsr


def line_matches(
    keys: Sequence[Tuple[Optional[str], Optional[str]]], route_name: str
) -> List[bool]:
    """这条线路名对应输入的哪些 way。`keys` 是每个 way 的 (line_key, base_key)。

    三档递进，**前一档命中就不再往下走**：

    1. 匹配键相同：名字一模一样（含别名归一）。
    2. 基本名相同：2.6.1 删掉了等级词，或线名本来不带等级词，沪宁沿江 ↔ 沪宁沿江高速线。
    3. way 的基本名是线路基本名的前缀：客里表的区段后缀没法机械地拆开，京包张包段
       只能靠「京包」前缀找到京包客专线。

    为什么必须逐档短路：基本名抹掉了速度等级，京广线与京广高速线在基本名上是同一个键。
    只要这条线在 OSM 里有严格同名正线（第 1 档），就绝不能再把另一等级的并行线拉进
    偏好集——那会把普速车次画到高铁正线上。第 2、3 档只在严格档完全落空时启用，此时
    这条线路名本来就没有同名正线，同基本名的 way 是唯一可用的证据。

    第 3 档可能让前缀相同的两条线互相认领对方的 way（「京包」与「京包张包段」），
    这在走廊内都是同一条物理走廊，认领到的候选仍会按贴在目标线上的里程占比排序。
    """
    strict, base = geo.line_match_key(route_name), geo.line_base_key(route_name)
    if strict:
        flags = [line_key == strict for line_key, _base in keys]
        if any(flags):
            return flags
    if base:
        flags = [_base == base for _line_key, _base in keys]
        if any(flags):
            return flags
        flags = [
            bool(_base) and len(_base) >= 2 and base.startswith(_base)  # type: ignore[arg-type]
            for _line_key, _base in keys
        ]
        if any(flags):
            return flags
    return [False] * len(keys)


def line_match_stage(
    keys: Sequence[Tuple[Optional[str], Optional[str]]], route_name: str
) -> Optional[str]:
    """[line_matches] 是靠哪一档命中的：`strict` / `base` / `prefix`，没命中是 None。

    只给诊断用（probe_line_match）：第 2、3 档命中说明线路库的名字与 OSM 分叉了，
    一条线从 strict 掉到 base/prefix 时值得看一眼是不是真的同一条线。
    """
    flags = line_matches(keys, route_name)
    if not any(flags):
        return None
    strict, base = geo.line_match_key(route_name), geo.line_base_key(route_name)
    if any(flag and line_key == strict for flag, (line_key, _b) in zip(flags, keys)):
        return "strict"
    if any(flag and _b == base for flag, (_k, _b) in zip(flags, keys)):
        return "base"
    return "prefix"


def line_way_flags(ways: Sequence[CachedWay], route_name: str) -> List[bool]:
    """[line_matches] 的便利包装：直接从 way 上取两个键。"""
    return line_matches([(way.line_key, way.base_key) for way in ways], route_name)


def _tags_to_flags(tags: dict) -> Tuple[bool, bool]:
    """把 OSM 标签折算成 (是否高铁, 是否普速)，与 rail_track_geometry 的判定一致。"""
    return geo.way_flags(tags)


def _bbox_cache_key(bbox: Tuple[float, float, float, float]) -> str:
    quantized = [round(value / BBOX_QUANTUM) * BBOX_QUANTUM for value in bbox]
    return "%.2f_%.2f_%.2f_%.2f" % tuple(quantized)


def _quantized_bbox(bbox: Tuple[float, float, float, float]) -> Tuple[float, float, float, float]:
    return tuple(round(value / BBOX_QUANTUM) * BBOX_QUANTUM for value in bbox)  # type: ignore[return-value]


# 磁盘缓存的内容版本。tile 文件里存的东西一变就要 +1，并让文件名带上它——这些缓存
# **没有任何新鲜度检查**（`RailSource.ways` 只看文件在不在），不改名就会静默读到旧
# 格式的数据。v2 起每条 way 多存一个 name（普速腿的偏好靠它）；v3 起 flags 多了
# 「废弃旧线」一位（bit 2）。
CACHE_FORMAT_VERSION = 3


class RailSource:
    """按 bbox 取数，带磁盘缓存；返回该范围内的全部 railway=rail way。"""

    name = "unknown"

    def __init__(self, cache_dir: Path) -> None:
        self.cache_dir = cache_dir
        self.cache_dir.mkdir(parents=True, exist_ok=True)

    def ways(self, bbox: Tuple[float, float, float, float]) -> List[CachedWay]:
        bbox = _quantized_bbox(bbox)
        cache_path = self.cache_dir / self.name / (
            f"{_bbox_cache_key(bbox)}.v{CACHE_FORMAT_VERSION}.json.gz"
        )
        if cache_path.exists():
            return _read_cache(cache_path)
        ways = self.fetch(bbox)
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        _write_cache(cache_path, ways)
        return ways

    def fetch(self, bbox: Tuple[float, float, float, float]) -> List[CachedWay]:
        raise NotImplementedError


def _read_cache(path: Path) -> List[CachedWay]:
    with gzip.open(path, "rt", encoding="utf-8") as handle:
        payload = json.load(handle)
    ways: List[CachedWay] = []
    for entry in payload:
        # v1 的 tile 只有 (flags, coords)。文件名已经带版本号，正常读不到这种，留着容错。
        if len(entry) == 2:
            flags, coords = entry
            name = None
        else:
            flags, name, coords = entry
        ways.append(
            CachedWay(
                is_hsr=bool(flags & 1),
                is_conventional=bool(flags & 2),
                coords=[tuple(c) for c in coords],
                name=name,
                deprecated=bool(flags & 4),
            )
        )
    return ways


def _write_cache(path: Path, ways: List[CachedWay]) -> None:
    payload = [
        (
            (1 if way.is_hsr else 0)
            | (2 if way.is_conventional else 0)
            | (4 if way.deprecated else 0),
            way.name,
            [[lat, lon] for lat, lon in way.coords],
        )
        for way in ways
    ]
    with gzip.open(path, "wt", encoding="utf-8") as handle:
        json.dump(payload, handle, separators=(",", ":"))


def _parse_overpass(payload: dict) -> List[CachedWay]:
    """解析 Overpass `out tags geom;` 的结果。"""
    ways: List[CachedWay] = []
    for element in payload.get("elements", []):
        if element.get("type") != "way":
            continue
        geometry = element.get("geometry") or []
        coords = [(point["lat"], point["lon"]) for point in geometry if "lat" in point]
        if len(coords) < 2:
            continue
        tags = element.get("tags") or {}
        is_hsr, is_conventional = _tags_to_flags(tags)
        deprecated = geo.is_deprecated_rail(tags)
        if (
            not (is_hsr or is_conventional)
            and not geo.is_service_rail(tags)
            and not deprecated
        ):
            continue  # 地铁/电车等非正线，直接丢掉
        ways.append(
            CachedWay(
                is_hsr,
                is_conventional,
                coords,
                geo.way_name(tags),
                deprecated=deprecated,
            )
        )
    return ways


def _parse_geojson(payload: dict) -> List[CachedWay]:
    """解析 osmium export 的 GeoJSON（坐标是 [lon, lat]）。"""
    ways: List[CachedWay] = []
    for feature in payload.get("features", []):
        properties = feature.get("properties") or {}
        deprecated = geo.is_deprecated_rail(properties)
        if properties.get("railway") != "rail" and not deprecated:
            continue
        is_hsr, is_conventional = _tags_to_flags(properties)
        if (
            not (is_hsr or is_conventional)
            and not geo.is_service_rail(properties)
            and not deprecated
        ):
            continue
        geometry = feature.get("geometry") or {}
        if geometry.get("type") != "LineString":
            continue
        coords = [(lat, lon) for lon, lat in geometry.get("coordinates") or []]
        if len(coords) < 2:
            continue
        ways.append(
            CachedWay(
                is_hsr,
                is_conventional,
                coords,
                geo.way_name(properties),
                deprecated=deprecated,
            )
        )
    return ways


class OverpassRailSource(RailSource):
    """Overpass API。

    overpass-api.de 在负载高时会直接断开连接（表现为 SSL EOF），因此单个 bbox
    先做几次指数退避重试，仍失败再拆成四块分别重试；四块合并仍为空才认输。
    拆块后每块的查询更轻，通常能绕开超时。
    """

    name = "overpass"

    def __init__(
        self,
        cache_dir: Path,
        endpoints: Sequence[str] = OVERPASS_ENDPOINTS,
        retries: int = 3,
        backoff_sec: float = 4.0,
    ) -> None:
        super().__init__(cache_dir)
        self.endpoints = list(endpoints) or list(OVERPASS_ENDPOINTS)
        self.retries = max(1, retries)
        self.backoff_sec = backoff_sec

    def fetch(self, bbox: Tuple[float, float, float, float]) -> List[CachedWay]:
        ways, error = self._try_bbox(bbox)
        if ways is not None:
            return ways

        print(f"    Overpass 各端点均失败（{error}），拆分 bbox 重试", file=sys.stderr)
        south, west, north, east = bbox
        mid_lat = (south + north) / 2.0
        mid_lon = (west + east) / 2.0
        quadrants = [
            (south, west, mid_lat, mid_lon),
            (south, mid_lon, mid_lat, east),
            (mid_lat, west, north, mid_lon),
            (mid_lat, mid_lon, north, east),
        ]
        merged: List[CachedWay] = []
        errors: List[str] = []
        for quadrant in quadrants:
            part, quadrant_error = self._try_bbox(quadrant)
            if part is None:
                errors.append(str(quadrant_error))
            else:
                merged.extend(part)
        if errors and not merged:
            raise RuntimeError("; ".join(errors[:2]))
        return merged

    def _try_bbox(
        self, bbox: Tuple[float, float, float, float]
    ) -> Tuple[Optional[List[CachedWay]], Optional[Exception]]:
        """把每个端点都试过；全部失败返回 (None, 最后一个错误)。

        返回空列表是合法的成功——那表示这个范围内确实没有铁路。
        """
        last_error: Optional[Exception] = None
        for attempt in range(self.retries):
            for endpoint in self.endpoints:
                try:
                    return self._query(endpoint, bbox), None
                except Exception as exc:
                    last_error = exc
                    print(f"    {endpoint} 失败：{str(exc)[:60]}", file=sys.stderr)
            if attempt + 1 < self.retries:
                time.sleep(self.backoff_sec * (2**attempt))
        return None, last_error

    def _query(
        self, endpoint: str, bbox: Tuple[float, float, float, float]
    ) -> List[CachedWay]:
        south, west, north, east = bbox
        query = (
            "[out:json][timeout:180];"
            f'way["railway"="rail"]({south:.4f},{west:.4f},{north:.4f},{east:.4f});'
            "out tags geom;"
        )
        data = urllib.parse.urlencode({"data": query}).encode()
        request = urllib.request.Request(
            endpoint,
            data=data,
            headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
        )
        with urllib.request.urlopen(request, timeout=240) as response:
            payload = json.loads(response.read().decode("utf-8"))
        return _parse_overpass(payload)


# 网格边长（度）。0.1° 约 11km，走廊 bbox 通常只跨几个格子；取大些省内存、
# 取小些每格 way 更少，0.1° 是实测的折中。
GRID_DEG = 0.1


class WayGrid:
    """把 way 按固定网格登记，供按 bbox 快速取数。

    单段走廊只有十几公里，逐段全表扫描（419k way × 5767 段）不可行；按 0.1°
    建格后，一段只碰几个格子里的几百条 way。
    """

    def __init__(self, grid_deg: float = GRID_DEG) -> None:
        self.grid_deg = grid_deg
        self.ways: List[CachedWay] = []
        self._bboxes: List[Tuple[float, float, float, float]] = []
        self._cells: Dict[Tuple[int, int], List[int]] = {}

    def add(self, way: CachedWay) -> None:
        index = len(self.ways)
        self.ways.append(way)
        latitudes = [point[0] for point in way.coords]
        longitudes = [point[1] for point in way.coords]
        bbox = (min(latitudes), min(longitudes), max(latitudes), max(longitudes))
        self._bboxes.append(bbox)
        for cell in self.cells_for_bbox(bbox):
            self._cells.setdefault(cell, []).append(index)

    def cells_for_bbox(
        self, bbox: Tuple[float, float, float, float]
    ) -> List[Tuple[int, int]]:
        size = self.grid_deg
        south, west, north, east = bbox
        return [
            (lat, lon)
            for lat in range(math.floor(south / size), math.floor(north / size) + 1)
            for lon in range(math.floor(west / size), math.floor(east / size) + 1)
        ]

    def find(self, bbox: Tuple[float, float, float, float]) -> List[CachedWay]:
        south, west, north, east = bbox
        seen: set[int] = set()
        found: List[CachedWay] = []
        for cell in self.cells_for_bbox(bbox):
            for index in self._cells.get(cell, ()):
                if index in seen:
                    continue
                seen.add(index)
                way_bbox = self._bboxes[index]
                # 格子只是粗筛，再按 way 的真实 bbox 相交细筛；走廊过滤交给下游。
                if (
                    way_bbox[0] <= north
                    and way_bbox[2] >= south
                    and way_bbox[1] <= east
                    and way_bbox[3] >= west
                ):
                    found.append(self.ways[index])
        return found

    def __len__(self) -> int:
        return len(self.ways)


class PbfRailSource(RailSource):
    """本地 china.osm.pbf：pyosmium 两遍扫描 + 网格索引。

    不用 osmium CLI（pip 只装得到 pyosmium，没有命令行工具），也不走基类的
    逐 bbox 磁盘缓存——整网读进内存后，每段取数只是按网格取下标，5767 段全部
    在本地内存完成，没有任何网络往返（Overpass 逐段取数实测 0.8 段/分钟，不可用）。

    **两遍，且两遍都在 C++ 侧预过滤**。这是整条管线最耗时的一步，关键约束是
    「Python 回调次数」而不是「扫描的字节数」：

    * 一遍 locations=True 不行：那要 pyosmium 给全国数亿个节点建位置索引，而铁路
      way 只引用其中约 160 万个；实测建索引时 CPU 几乎不动（40 秒才 6 秒 CPU）、
      内存一路涨，而且 Windows wheel 根本没编进省内存的 sparse_mem。
    * 不带过滤器地扫节点更不行：那意味着数亿次 Python 回调（实测 496 秒），而全
      进程只占 1 个核——总 CPU 利用率因此常年只有个位数。

    所以给每一遍都挂上 C++ 过滤器，把交给 Python 的对象数压到与铁路数据同量级：

      第一遍 KeyFilter('railway')  —— 只放行 railway=* 的对象（约 50 万个）：
                                      收 way 的节点号序列 + 车站节点坐标；
      第二遍 IdFilter(要用的节点号) —— 只放行 160 万个待解析节点，取它们的坐标。

    两遍都是顺序扫描，内存只与铁路数据量成正比（实测 ~300MB 量级）。
    """

    name = "pbf"

    def __init__(
        self,
        cache_dir: Path,
        pbf_path: Path,
        grid_deg: float = GRID_DEG,
        stations_context: Optional[Tuple[Path, Path]] = None,
    ) -> None:
        super().__init__(cache_dir)
        if not pbf_path.exists():
            raise RuntimeError(f"找不到 PBF 文件：{pbf_path}")
        self.pbf_path = pbf_path
        self.grid = WayGrid(grid_deg)
        self._stations: Dict[str, Tuple[str, float, float]] = {}
        self._station_candidates: Dict[str, List[Tuple[str, float, float]]] = {}
        self._primary_candidates: Dict[str, List[Tuple[str, float, float]]] = {}
        self._primary_stations: Dict[str, Tuple[str, float, float]] = {}
        self._verified: Dict[str, Tuple[str, float, float]] = {}
        self._fixes: List[StationFix] = []
        # (routes.db, coordinates.csv)：有这两份才能按线路消歧车站坐标；缺省不消歧，
        # 退回「CSV 基线 + OSM first-wins」的老行为（单测里的小 PBF 就不需要它们）。
        self._stations_context = stations_context
        self._load()

    def _collect_ways(self, wanted: set) -> List[Tuple[bool, bool, List[int], Optional[str]]]:
        """第一遍：留下铁路 way 的 (高铁?, 普速?, 节点号序列, 线路名)，并把节点号收进 wanted。

        顺带收 railway=station/halt 的节点坐标——车站节点也带 railway 标签，正好
        被同一个 KeyFilter 放行，不必为此多扫一遍 PBF。
        """
        import osmium

        collected: List[
            Tuple[bool, bool, List[int], Optional[str], bool]
        ] = []
        source = self

        class WayCollector(osmium.SimpleHandler):
            def way(self, w: osmium.osm.Way) -> None:
                # 两者皆假有两种可能：真正的站场/侧线、废弃旧线，或者根本不是正线
                # （地铁、电车）。前两种要留着当连接线（见 geo.is_service_rail 与
                # geo.is_deprecated_rail），后一种才丢。
                is_hsr, is_conventional = geo.way_flags(w.tags)
                deprecated = geo.is_deprecated_rail(w.tags)
                if not (is_hsr or is_conventional):
                    if not geo.is_service_rail(w.tags) and not deprecated:
                        return
                node_ids = [node.ref for node in w.nodes]
                if len(node_ids) < 2:
                    return
                wanted.update(node_ids)
                collected.append(
                    (
                        is_hsr,
                        is_conventional,
                        node_ids,
                        geo.way_name(w.tags),
                        deprecated,
                    )
                )

            def node(self, n: osmium.osm.Node) -> None:
                railway = n.tags.get("railway")
                # 线路所在 OSM 里是命名 junction 节点（曹坊线路所、裕民线路所…），
                # 客里表把它们当车站列在正线/联络线上，不收就会整段缺坐标。
                if railway not in ("station", "halt") and not (
                    railway == "junction" and n.tags.get("name")
                ):
                    return
                if _is_metro_station(n.tags):
                    return
                location = n.location
                if location.valid():
                    source._add_station(n.tags, location.lat, location.lon)

        WayCollector().apply_file(
            str(self.pbf_path),
            locations=False,
            filters=[osmium.filter.KeyFilter("railway")],
        )
        return collected

    def _resolve_locations(self, wanted: set) -> Dict[int, Tuple[float, float]]:
        """第二遍：只放行要用的节点号，取它们的坐标。

        过滤掉无关节点后就不需要 locations=True —— 节点自身的坐标总是可读的，
        位置索引只在「从 way 反查节点」时才用得着。
        """
        import osmium

        locations: Dict[int, Tuple[float, float]] = {}

        class NodeCollector(osmium.SimpleHandler):
            def node(self, n: osmium.osm.Node) -> None:
                location = n.location
                if location.valid():
                    locations[n.id] = (location.lat, location.lon)

        NodeCollector().apply_file(
            str(self.pbf_path),
            locations=False,
            filters=[osmium.filter.IdFilter(wanted)],
        )
        return locations

    def _load(self) -> None:
        import osmium  # 延迟导入：不用 --source pbf 时不强制依赖 pyosmium

        started = time.time()
        wanted: set = set()
        raw_ways = self._collect_ways(wanted)
        first_pass = time.time()

        locations = self._resolve_locations(wanted)
        second_pass = time.time()
        # 三份大结构（way 的节点号序列、待解析节点集合、解析出的坐标）加起来上 GB，
        # 这里每样用完就放：16 个 worker 同时加载时，峰值是它们相加还是取最大，
        # 决定了这台机器能不能跑满。
        node_refs = len(wanted)
        del wanted

        # 按下标走、用完就把槽位置空（不是 pop：顺序变了会影响路径的择优结果）。
        for index in range(len(raw_ways)):
            (
                is_hsr,
                is_conventional,
                node_ids,
                way_name,
                deprecated,
            ) = raw_ways[index]
            raw_ways[index] = None
            coords = [locations[node_id] for node_id in node_ids if node_id in locations]
            if len(coords) >= 2:
                self.grid.add(
                    CachedWay(
                        is_hsr,
                        is_conventional,
                        coords,
                        way_name,
                        deprecated=deprecated,
                    )
                )
        del raw_ways, locations  # 两份坐标表都不能逐条 pop：相邻 way 共用接轨节点

        resolved_at = time.time()
        self._resolve_stations()
        save_osm_stations(
            self.cache_dir, self.station_coordinates(), self._verified, self._fixes
        )
        print(
            f"  PBF 读入       : {len(self.grid)} 条 way、{node_refs} 个节点引用、"
            f"{len(self.station_coordinates())} 个车站键"
            f"（第一遍 {first_pass - started:.0f}s、第二遍 {second_pass - first_pass:.0f}s"
            + (
                f"、坐标消歧 {time.time() - resolved_at:.0f}s"
                if self._stations_context
                else ""
            )
            + "）",
            file=sys.stderr,
        )

    def _resolve_stations(self) -> None:
        """按线路几何消歧同名车站，结果进 [verified_stations]；不消歧时是空操作。"""
        if not self._stations_context:
            return
        routes_db, coordinates_path = self._stations_context
        candidates: Dict[str, List[Tuple[str, float, float]]] = {
            key: list(values)
            for key, values in self._primary_candidates.items()
            if values
        }
        # 别名候选只在没有本名节点时参与：有本名说明这站确实叫这个名字，借名的
        # 旧名节点不能顶掉它。CSV 不算本名节点——客里表里的站往往早就改过名，
        # 只靠 OSM 的 old_name 才找得到现在的节点（老古沟→金山湾就是这种）。
        for key, values in self._station_candidates.items():
            if key in self._primary_candidates:
                continue
            for item in values:
                _append_candidate(candidates, key, *item)
        for name, latitude, longitude in _csv_candidates(coordinates_path):
            for key in _station_keys(name):
                _append_candidate(candidates, key, name, latitude, longitude)
        # 报告里的「旧值」要和改动前真正写进库的一致，也就是套着 30km 守卫的那一份。
        current = StationCoordinateIndex.from_sources(
            self.station_coordinates(), coordinates_path
        )
        fallback = {
            key: coordinate
            for key in candidates
            if (coordinate := current.get(key)) is not None
        }
        self._verified, self._fixes = disambiguate_stations(
            self.grid,
            candidates,
            routes_station_names(routes_db),
            fallback,
        )

    def verified_stations(self) -> Dict[str, Tuple[str, float, float]]:
        """经线路消歧确认的车站坐标（优先级高于 coordinates.csv）。"""
        return self._verified

    def station_fixes(self) -> List[StationFix]:
        """本进程做过的坐标修正，供日志展示。"""
        return self._fixes

    def _add_station(self, tags: object, latitude: float, longitude: float) -> None:
        """登记一个车站节点的全部别名与坐标。

        同一个站名在全国有几十个同名节点，这里**全部留下**（去重按坐标），
        由 [disambiguate_stations] 用线路几何挑出对的那个；`_stations` 只保留
        先扫到的那个，供没有线路上下文时兜底（也就是改动前的行为）。

        每个别名都登记：`name` 是英文而 `name:zh` 是中文时，客里表用的是中文，
        只留第一个会把这条站彻底查不到。

        本名（`name`/`name:zh`）另记一份：改过名的站会把旧名让给别人，只有本名
        这份能把坐标抢回来，详见 [_PRIMARY_NAME_FIELDS]。
        """
        for field in ("name", "name:zh", "alt_name", "old_name"):
            alias = tags.get(field)
            if not alias:
                continue
            primary = field in _PRIMARY_NAME_FIELDS
            for key in _station_keys(alias):
                _append_candidate(
                    self._station_candidates, key, alias, latitude, longitude
                )
                self._stations.setdefault(key, (alias, latitude, longitude))
                if primary:
                    _append_candidate(
                        self._primary_candidates, key, alias, latitude, longitude
                    )
                    self._primary_stations.setdefault(
                        key, (alias, latitude, longitude)
                    )

    def station_coordinates(self) -> Dict[str, Tuple[str, float, float]]:
        """归一化站名 → (原始站名, 纬度, 经度)；本名优先于别名。

        别名只能补本名没覆盖的 key。兜底坐标（没有线路上下文时直接写库）也要守
        这条，否则常平站又会顶掉东莞站。
        """
        merged = dict(self._stations)
        merged.update(self._primary_stations)
        return merged

    def station_candidates(self) -> Dict[str, List[Tuple[str, float, float]]]:
        """归一化站名 → 全部同名候选坐标（含别名去重）。"""
        return self._station_candidates

    def ways(self, bbox: Tuple[float, float, float, float]) -> List[CachedWay]:
        """返回与 bbox 相交的 way；内存网格索引，不走基类的磁盘缓存。"""
        return self.grid.find(bbox)


def _osm_stations_path(cache_dir: Path) -> Path:
    return cache_dir / PbfRailSource.name / OSM_STATIONS_CACHE


def _station_fixes_path(cache_dir: Path) -> Path:
    return cache_dir / PbfRailSource.name / OSM_STATION_FIXES_CACHE


@dataclass
class OsmStationSet:
    """从 PBF 抽出的车站坐标。

    * [stations]：按站名 first-wins 的兜底表，用法与改动前一致（受 30km 守卫约束）；
    * [verified]：经线路消歧确认过的坐标，优先级高于 coordinates.csv。

    分两份是因为两者的可信度不同：verified 是「离本线路的 way 几百米」这个几何
    事实断定的，stations 只是「扫到第一个同名节点」。
    """

    stations: Dict[str, Tuple[str, float, float]] = field(default_factory=dict)
    verified: Dict[str, Tuple[str, float, float]] = field(default_factory=dict)

    def __bool__(self) -> bool:
        return bool(self.stations or self.verified)

    def __len__(self) -> int:
        return len(self.stations)


def _write_json_atomic(path: Path, payload: object) -> None:
    """先写同目录临时文件再原子替换。

    PBF 路径下 16 个 worker 会各自写一遍同一份缓存，直接写同一个路径有读到半截
    文件的风险；内容本来就完全一致，谁最后落地都一样。
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f"{path.name}.{os.getpid()}.tmp")
    temporary.write_text(
        json.dumps(payload, ensure_ascii=False), encoding="utf-8"
    )
    os.replace(temporary, path)


def save_osm_stations(
    cache_dir: Path,
    stations: Mapping[str, Tuple[str, float, float]],
    verified: Optional[Mapping[str, Tuple[str, float, float]]] = None,
    fixes: Sequence[StationFix] = (),
) -> None:
    """写车站坐标缓存，第 4 位标记该坐标是否经线路消歧验证过。

    同时写一份修正清单：消歧要读 PBF 才能算，而之后的运行都吃缓存、不读 PBF，
    清单不落盘就再也看不到了——这份清单正是「改了哪些站」唯一可核对的地方。
    """
    verified_keys = set(verified or {})
    payload = {
        key: [value[0], value[1], value[2], key in verified_keys]
        for key, value in stations.items()
    }
    for key, value in (verified or {}).items():
        payload[key] = [value[0], value[1], value[2], True]
    _write_json_atomic(_osm_stations_path(cache_dir), payload)

    if fixes:
        _write_json_atomic(
            _station_fixes_path(cache_dir),
            [
                [fix.name, *fix.old, *fix.new, fix.line, fix.distance_km, fix.moved_km]
                for fix in fixes
            ],
        )


def load_station_fixes(cache_dir: Path) -> List[StationFix]:
    """读坐标修正清单；没有或读不动就返回空。"""
    path = _station_fixes_path(cache_dir)
    if not path.exists():
        return []
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
        return [
            StationFix(
                name=str(row[0]),
                old=(float(row[1]), float(row[2])),
                new=(float(row[3]), float(row[4])),
                line=str(row[5]),
                distance_km=float(row[6]),
                moved_km=float(row[7]),
            )
            for row in payload
        ]
    except (OSError, ValueError, TypeError, KeyError, IndexError):
        return []


def load_osm_stations(cache_dir: Path) -> Optional[OsmStationSet]:
    """读车站坐标缓存；没有或读不动就返回 None（调用方回退到只用 CSV）。

    这样「只看计划」不必为了车站坐标先读一遍 1.7GB 的 PBF。损坏的缓存一律当
    没有——重扫 PBF 的代价是几十秒到几分钟，不该让一个截断的 JSON 把整条管线打断。

    旧缓存（改动前写的）只有三元组、没有验证标记，一律当未验证：那些坐标是
    first-wins 的，本来就该继续受 30km 守卫约束。想要消歧过的坐标得让管线带着
    `stations_context` 重读一次 PBF。
    """
    path = _osm_stations_path(cache_dir)
    if not path.exists():
        return None
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(payload, dict):
            return None
        result = OsmStationSet()
        for key, value in payload.items():
            entry = (str(value[0]), float(value[1]), float(value[2]))
            if len(value) > 3 and value[3]:
                result.verified[key] = entry
            else:
                result.stations[key] = entry
        return result
    except (OSError, ValueError, TypeError, KeyError, IndexError):
        return None


# --------------------------------------------------------------------------
# 车站坐标消歧：用线路几何在全部同名候选里挑对的那个
# --------------------------------------------------------------------------


@dataclass
class StationFix:
    """一次坐标修正，供日志/报告展示。"""

    name: str
    old: geo.Coord
    new: geo.Coord
    line: str
    distance_km: float  # 新坐标离该线路的 way 的距离
    moved_km: float     # 相对旧坐标挪了多远


def routes_station_names(routes_db: Path) -> Dict[str, List[str]]:
    """线路名 → 站名序列（按 seq）。与 enumerate_legs 挑线路的方式一致。"""
    connection = sqlite3.connect(f"file:{routes_db}?mode=ro", uri=True)
    try:
        result: Dict[str, List[str]] = {}
        for route_name, line_id in _pick_routes(connection):
            rows = connection.execute(
                """
                SELECT station FROM line_stations
                WHERE line_id = ? ORDER BY seq
                """,
                (line_id,),
            ).fetchall()
            result[route_name] = [row[0] for row in rows]
        return result
    finally:
        connection.close()


def _csv_candidates(path: Path) -> List[Tuple[str, float, float]]:
    """coordinates.csv 的全部行，作为同名候选取集的一部分。"""
    rows: List[Tuple[str, float, float]] = []
    for line in path.read_text(encoding="utf-8-sig").splitlines()[1:]:
        row = _parse_csv_row(line)
        if row is not None:
            rows.append(row)
    return rows


class LineWayLookup:
    """「某个坐标离某条线路的 way 有多近」。

    车站节点在 OSM 里通常是轨道旁的独立点（不在 way 的节点序列里），所以判断
    「这个候选是不是在这条线上」只能按空间距离查。同名站会出现在多条线上，同一
    个坐标会被反复查，因此按坐标（毫米级取整）缓存 way 列表。

    线路名比对用 [geo.line_match_key]（不是 [geo.route_key]）：客里表的线路名带区段
    后缀，OSM 的 way 名不带，`成都西环线安红段` 与 `成都西环线` 只有前者认得出同一条线。
    """

    def __init__(self, grid: "WayGrid", radius_km: float) -> None:
        self._grid = grid
        self._radius_km = radius_km
        self._ways: Dict[Tuple[float, float], List[CachedWay]] = {}
        self._distances: Dict[Tuple[float, float, str], float] = {}

    def _ways_near(self, coordinate: geo.Coord) -> List[CachedWay]:
        key = (round(coordinate[0], 3), round(coordinate[1], 3))
        cached = self._ways.get(key)
        if cached is None:
            cached = self._grid.find(
                geo.bbox_for_corridor(coordinate, coordinate, self._radius_km)
            )
            self._ways[key] = cached
        return cached

    def distance_to_line(self, coordinate: geo.Coord, route_name: str) -> float:
        """候选坐标到该线路 way 的最短距离；半径内没有该线路的 way 时为 inf。

        `line_match_key` 在第一个「线」/「铁路」处截断，正好吃掉区段后缀；速度等级词
        （高速/城际/专线）仍然保留，不会把京广线与京广高速线混成一条。
        """
        line_key = geo.line_match_key(route_name)
        key = (round(coordinate[0], 3), round(coordinate[1], 3), line_key)
        cached = self._distances.get(key)
        if cached is not None:
            return cached
        best = float("inf")
        for way in self._ways_near(coordinate):
            # 废弃旧线不能拿来给车站坐标作证：改线后旧线可能整条离现行站场很远，
            # 拿它当「这条线」反而会把好好的坐标挪走。
            if way.deprecated:
                continue
            if not way.name or geo.line_match_key(way.name) != line_key:
                continue
            distance = geo.path_distance_km(coordinate, way.coords)
            if distance < best:
                best = distance
        # way 的 bbox 与搜索框相交、但几何仍可能在半径外，这种不算「在这条线上」。
        if best > self._radius_km:
            best = float("inf")
        self._distances[key] = best
        return best


def disambiguate_stations(
    grid: "WayGrid",
    candidates: Mapping[str, Sequence[Tuple[str, float, float]]],
    line_stations: Mapping[str, Sequence[str]],
    fallback: Mapping[str, geo.Coord],
    radius_km: float = LINE_SNAP_RADIUS_KM,
) -> Tuple[Dict[str, Tuple[str, float, float]], List[StationFix]]:
    """在全部同名候选里，挑「离它所在线路最近」的那个坐标。

    这是坐标解析的仲裁者：coordinates.csv（维基数据按站名取坐标）和 OSM 的车站
    节点（同名 first-wins）都会把通用站名匹配到外省，谁都不能单独当真。但两者
    都不对时，「正确的新立屯必然紧邻名为新义线的 way」这条约束仍然成立——它来自
    轨道几何本身，与那两份文件无关。

    只处理**有两个以上候选**且**知道它属于哪些线路**的站名：单候选没有什么可挑，
    没有线路上下文的站无从判断（留给 [StationCoordinateIndex.from_sources] 的
    30km 守卫兜底）。所有线路里最近的距离仍超过 [radius_km] 时不硬挪，保持原值。

    返回 (被修正的键 → 坐标, 修正清单)。未列出的键沿用原值。
    """
    lines_by_station: Dict[str, List[str]] = {}
    for route_name, names in line_stations.items():
        for name in names:
            for key in _station_keys(name):
                lines = lines_by_station.setdefault(key, [])
                if route_name not in lines:
                    lines.append(route_name)

    lookup = LineWayLookup(grid, radius_km)
    resolved: Dict[str, Tuple[str, float, float]] = {}
    fixes: List[StationFix] = []

    for key, options in candidates.items():
        if len(options) < 2:
            continue
        lines = lines_by_station.get(key)
        if not lines:
            continue
        best: Optional[Tuple[str, float, float]] = None
        best_line = ""
        best_distance = float("inf")
        for alias, latitude, longitude in options:
            coordinate = (latitude, longitude)
            for route_name in lines:
                distance = lookup.distance_to_line(coordinate, route_name)
                if distance < best_distance:
                    best, best_line, best_distance = (
                        (alias, latitude, longitude),
                        route_name,
                        distance,
                    )
        if best is None or best_distance == float("inf"):
            continue

        resolved[key] = best
        current = fallback.get(key)
        if current is None or geo.haversine_km(current, (best[1], best[2])) > 1e-6:
            fixes.append(
                StationFix(
                    name=best[0],
                    old=current or (float("nan"), float("nan")),
                    new=(best[1], best[2]),
                    line=best_line,
                    distance_km=best_distance,
                    moved_km=(
                        geo.haversine_km(current, (best[1], best[2])) if current else 0.0
                    ),
                )
            )
    return resolved, fixes


def print_station_fixes(fixes: Sequence[StationFix], limit: int = 20) -> None:
    """打印坐标修正清单：这类改动直接影响画出来的位置，必须可核对。"""
    if not fixes:
        return
    print(f"  坐标消歧     : 修正 {len(fixes)} 个站的坐标（按线路就近）")
    for fix in sorted(fixes, key=lambda item: -item.moved_km)[:limit]:
        print(
            f"      {fix.name:10} {fix.old[0]:.4f},{fix.old[1]:.4f}"
            f" → {fix.new[0]:.4f},{fix.new[1]:.4f}"
            f"（挪 {fix.moved_km:.0f}km，离 {fix.line} {fix.distance_km * 1000:.0f}m）"
        )
    if len(fixes) > limit:
        print(f"      …另有 {len(fixes) - limit} 个")


def discard_implausible_station_coordinates(
    index: StationCoordinateIndex, routes_db: Path
) -> List[Tuple[str, str, str]]:
    """舍去「与前后站距离对不上里程」的车站坐标，返回 (站名, 前站, 后站)。

    这是坐标消歧之外的**第二道独立裁判**。消歧靠「正确的站必然紧邻本线路的 way」，
    对「CSV 和 OSM 都挑了同名异地、而正确位置没有 OSM 节点可吸附」的站无能为力
    （永乐在南昆线，两源却都指向北京永乐店）。但这些站还有一个与两份坐标文件都
    无关的约束：routes.db 的逐站里程桩。铁路里程恒不短于直线距离，所以坐标飞到
    外省的站，它与前后站的直线距离会远大于里程桩之差——[geo.suspect_leg_reason]
    就是这个判据，只不过 [enumerate_legs] 只拿它标记那条腿失败，从不修正坐标。

    这里把它上移到坐标生成之后、枚举之前：逐线走站序，对每个**中间站**，若它到
    前站、到后站两段都被判异常，那它就是两段异常的共同原因——舍去它的坐标。

    不走 [enumerate_legs] 之后再删，是因为那样只能删掉整条腿；舍去坐标则让前后两
    站桥接成一条里程正确的长段，代价只有中间那一个站（本来也是错的位置）不显示。

    端点站只有一个邻居，异常可能是邻居错、也可能是自己错，分不清，不动——留给
    现有的 leg 级 suspect 标记。
    """
    discarded: List[Tuple[str, str, str]] = []
    seen: set = set()
    connection = sqlite3.connect(f"file:{routes_db}?mode=ro", uri=True)
    try:
        for _route_name, line_id in _pick_routes(connection):
            rows = connection.execute(
                """
                SELECT seq, station, km
                FROM line_stations WHERE line_id = ?
                ORDER BY seq
                """,
                (line_id,),
            ).fetchall()

            # 与 enumerate_legs 完全一致的取站方式：跳过无坐标站、合并相邻同坐标站。
            located: List[Tuple[str, geo.Coord, Optional[float]]] = []
            for _seq, station_name, mileage in rows:
                coordinate = index.find(station_name)
                if coordinate is None:
                    continue
                if located and located[-1][1] == coordinate:
                    continue
                located.append((station_name, coordinate, mileage))

            for position in range(1, len(located) - 1):
                prev_name, prev_coord, prev_mileage = located[position - 1]
                name, coord, mileage = located[position]
                next_name, next_coord, next_mileage = located[position + 1]
                # 按归一化键去重：同一条线写「新立屯」、另一条写「新立屯站」时，
                # find 认作同一个站，这里也只该报一次（remove 本来就两种情况都删）。
                keys = _station_keys(name)
                if not keys or keys[-1] in seen:
                    continue
                if (
                    geo.suspect_leg_reason(
                        prev_coord, coord, _leg_mileage(prev_mileage, mileage)
                    )
                    is None
                ):
                    continue
                if (
                    geo.suspect_leg_reason(
                        coord, next_coord, _leg_mileage(mileage, next_mileage)
                    )
                    is None
                ):
                    continue
                seen.add(keys[-1])
                discarded.append((name, prev_name, next_name))
    finally:
        connection.close()

    # 先收集、后删除：遍历期间还要用这些坐标判断别的站。
    for name, _prev_name, _next_name in discarded:
        index.remove(name)
    return discarded


def print_discarded_stations(
    discarded: Sequence[Tuple[str, str, str]], limit: int = 20
) -> None:
    """打印被舍去的车站坐标：这类改动会让站点从地图上消失，必须可核对。"""
    if not discarded:
        return
    print(f"  坐标舍去     : {len(discarded)} 个站（与前后站的里程都对不上，前后桥接）")
    for name, prev_name, next_name in discarded[:limit]:
        print(f"      {name:10} 夹在 {prev_name} 与 {next_name} 之间")
    if len(discarded) > limit:
        print(f"      …另有 {len(discarded) - limit} 个")


def rail_data_for_leg(
    source: RailSource, leg: Leg, corridor_km: Optional[float] = None
) -> geo.RailData:
    # 只取走廊范围内的数据：plan_leg 里的 corridor_filter 会丢掉走廊外的一切，
    # 所以 bbox 按走廊宽度收紧既不影响结果，又能大幅减少取数量。宽走廊重试时
    # 传进来的 `corridor_km` 必须与 `plan_leg` 用的一致，否则取数范围和过滤范围脱节。
    if corridor_km is None:
        corridor_km = geo.corridor_km_for(leg.start, leg.end)
    bbox = geo.bbox_for_corridor(leg.start, leg.end, corridor_km)
    ways = source.ways(bbox)
    # 废弃旧线只收「与本线严格同名」的那几条，当非偏好的连接线用：现行线位在 OSM 里
    # 缺了一段时，旧线是唯一还留着那段几何的东西（见 geo.is_deprecated_rail）。别的
    # 线路的旧线一律不进屋——否则它们会在没有名字证据的腿里和现行正线平起平坐。
    # 进图之后由 `geo.plan_leg_with_fallback` 决定用不用：第一遍会先把它们剔除，
    # 结果不可信时才拿含旧线的图重算一次。
    strict_key = geo.line_match_key(leg.route_name)
    ways = [
        way
        for way in ways
        if not way.deprecated or (strict_key and way.line_key == strict_key)
    ]
    lines = [way.coords for way in ways]
    # 偏好集以线路名为准（三档递进，见 [line_matches]）：名字一旦对上，就只认同名
    # way，高铁腿也不再并入等级标签（否则并行的高铁线会把两边的 ratio 一起刷到 1）。
    # 名字全线落空时，高铁腿才退回 OSM 标签；普速腿没有可用的标签，偏好集为空。
    #
    # 「名字对上了没有」只看现行正线：旧线永远不算本线，也不能因为它同名就关掉高铁腿
    # 的标签兜底。
    active = [way for way in ways if not way.deprecated]
    active_matched = line_way_flags(active, leg.route_name)
    any_match = any(active_matched)
    preferred: List[bool] = []
    active_index = 0
    for way in ways:
        if way.deprecated:
            preferred.append(False)
            continue
        preferred.append(
            way.preferred_for(
                leg.profile,
                active_matched[active_index],
                tags_fallback=not any_match,
            )
        )
        active_index += 1
    return geo.RailData(
        lines=lines,
        preferred=preferred,
        names=[way.name for way in ways],
        name_matched=any_match,
        deprecated=[way.deprecated for way in ways],
    )


# --------------------------------------------------------------------------
# 逐段规划
# --------------------------------------------------------------------------


@dataclass
class LegResult:
    leg: Leg
    plan: geo.LegPlan
    # 这一段的偏好集是怎么来的：`way-name`（走廊里有 way 的名字对上了本线，高铁/
    # 普速都算）/ `tags`（名字对不上，高铁腿退回 OSM 等级标签）/ `none`（名字对不上
    # 且是普速腿，偏好集为空、纯按几何选路）。
    preferred_basis: str = ""


# 宽走廊重试：默认走廊按起终点直线距离算（`geo.corridor_km_for`），站与站之间
# 一旦有大弯，正线就会整段落在走廊外，图被切成两半、报 `no_path`。实测宁铜线
# 南京→中华门 的直线只有 9.1km、走廊 10km，而正线绕着城南走，最远处偏出 10.4km；
# 京沪高速线 北京南→廊坊 也是同一回事（黄村一带偏出 14.6km）。这类段把走廊放宽
# 重取一次就能接上，全量 87 条失败里 41 条是这么救回来的。
#
# 上限 80km 是被「正线整段绕着走」的段顶出来的：格库线 依吞布拉克→米兰 直线 138km、
# 里程 230km，正线先向东北进阿尔金山、再折回西北，最远处离弦线 66km——45km 的上限
# 让这一段的图始终断开（no_path），放到 2×（69km）才连上，走出来的 231km 与里程
# 只差 0.6%。上限再高只会把取数范围扩到别的干线上，收益归论证环节管。
WIDE_CORRIDOR_FACTORS = (2.0, 4.0)
WIDE_CORRIDOR_MAX_KM = 80.0
# 哪些失败值得放宽了再试：图断开/吸附不上，以及「找到了但绕得太离谱」——窄走廊
# 里被迫绕站场环线的情形不少（津山线 秦皇岛→龙家营 窄走廊 22km+，宽走廊 10.4km）。
WIDE_RETRY_REASONS = frozenset(
    {"no_path", "snap_failed", "empty_graph", "no_rail_data", "circuitous"}
)
# 宽走廊取到的路要有证据才收：运价里程对得上，或者大半路程压在本线的同名 way 上。
# 不符合就宁可继续报失败——走廊放到 45km 后，图上最省事的路可能是旁边另一条干线
# （磁莱线 磁窑→莱芜东 给出的是 京沪线+辛泰线 87.5km，而里程表是 120km）。
WIDE_ACCEPT_RATIO = 0.5


def _wide_attempt_is_credible(plan: geo.LegPlan, leg: Leg) -> bool:
    if not plan.ok:
        return False
    length = plan.length_km or 0.0
    if geo.mileage_corroborates(length, leg.mileage_km):
        return True
    if (plan.preferred_ratio or 0.0) < WIDE_ACCEPT_RATIO:
        return False
    if leg.mileage_km is None or leg.mileage_km <= 0:
        return True
    # 名字对得上还不够。宽走廊把两条线之间的断口一起收了进来，最省事的路可能是
    # 「先绕到远处的汇合点、再沿平行线折回来」——兴泉铁路 永安南→大田北 就是这样：
    # 实长 91.6km、贴线率 0.85，可里程表只有 64km，多出来的 27km 是先沿鹰厦线向北
    # 走了 13km 再原路南下。里程表在这里是唯一的尺子：折返一定让实长显著超过里程。
    # 只拦「长得离谱」，短于里程不拦——吸附空隙只会让实长偏短，不是错误信号。
    return length <= leg.mileage_km + max(
        geo.MILEAGE_CORROBORATION_KM, geo.MILEAGE_CORROBORATION_RATIO * leg.mileage_km
    )


def plan_leg_with_source(
    source: RailSource,
    leg: Leg,
    step_m: float,
    detour_ratio: float = geo.DEFAULT_DETOUR_RATIO,
    jump_radius_km: float = geo.DEFAULT_JUMP_RADIUS_KM,
) -> LegResult:
    # 坐标不可信的段在枚举阶段就定好了：取数毫无意义（走廊会覆盖半个国家），直接记失败。
    if leg.suspect_reason is not None:
        return LegResult(leg, geo.LegPlan(ok=False, reason=leg.suspect_reason))

    def attempt(corridor_km: Optional[float]) -> Tuple[geo.RailData, geo.LegPlan, str]:
        rail = rail_data_for_leg(source, leg, corridor_km)
        if rail.name_matched:
            basis = "way-name"
        elif any(rail.preferred):
            basis = "tags"
        else:
            basis = "none"
        plan = geo.plan_leg_with_fallback(
            leg.start,
            leg.end,
            rail,
            leg.profile,
            mileage_km=leg.mileage_km,
            step_m=step_m,
            detour_ratio=detour_ratio,
            jump_radius_km=jump_radius_km,
            corridor_km=corridor_km,
        )
        return rail, plan, basis

    try:
        rail, plan, basis = attempt(None)
    except Exception as exc:
        return LegResult(leg, geo.LegPlan(ok=False, reason=f"fetch_failed: {exc}"))

    if plan.ok or plan.reason not in WIDE_RETRY_REASONS:
        return LegResult(leg, plan, basis)

    base_km = geo.corridor_km_for(leg.start, leg.end)
    for factor in WIDE_CORRIDOR_FACTORS:
        width = min(WIDE_CORRIDOR_MAX_KM, base_km * factor)
        if width <= base_km * 1.0001:  # 已经在上限上，再放宽没有意义
            break
        try:
            _wide_rail, wide_plan, wide_basis = attempt(width)
        except Exception:
            # 取数失败就用默认走廊的结论；重试本来就是锦上添花，不该把失败原因改坏。
            continue
        if _wide_attempt_is_credible(wide_plan, leg):
            return LegResult(leg, wide_plan, wide_basis)
    return LegResult(leg, plan, basis)


# --------------------------------------------------------------------------
# 逐段规划：父进程读一遍 PBF，按段把走廊数据随任务下发
# --------------------------------------------------------------------------
#
# 逐段规划是纯 Python 的 CPU 活（走廊过滤 + 构图 + Yen k-最短路），线程池拿不到加速
# ——GIL 挡着，所以用进程池。
#
# 难点在数据怎么到 worker 手里。`PbfRailSource` 那座网格几百 MB，Windows 只有 spawn，
# 子进程既继承不到也不能 pickle。原来的做法是每个 worker 启动时各读一遍 PBF：8 个
# worker 就是 8 遍 1.6 GB 的顺序读，每遍 20~40s；内存紧时还要用信号量排队，光加载就
# 吃掉五分钟以上。
#
# 现在改成**父进程读一遍**：`_leg_tasks` 在父进程里按 bbox 取走廊数据，把这一段要用的
# `RailData` 连同参数发给 worker，worker 只算几何。走廊数据每段只有几百 KB 到几 MB，
# 管道传得动；父进程取数是内存网格的索引查询，边取边发，与 worker 的规划流水并行。
# 内存账从「worker 数 × 0.6GB」降到「父进程 0.6GB + 少量在途数据」，`--workers` 也不再
# 受可用内存约束。
#
# 宽走廊重试要换一个 bbox 重取数据，worker 手上没有数据源，所以它留在父进程：先按默认
# 走廊算完，失败且属于 `WIDE_RETRY_REASONS` 的段再回到父进程重试（失败是少数，顺序
# 重算不值一并行）。


@dataclass
class LegTask:
    """一段轨道的规划输入：数据由父进程取好，worker 只管算。

    `rail=None` 有两种情况：坐标不可信（`leg.suspect_reason`，枚举阶段就定好了）或
    取数抛了异常（`fetch_error`）。两种情况都直接记失败，不进几何。
    """

    leg: Leg
    rail: Optional[geo.RailData]
    step_m: float
    detour_ratio: float
    jump_radius_km: float
    # 宽走廊重试用：取数与 corridor 过滤都按这个宽度来；None 表示默认走廊。
    corridor_km: Optional[float] = None
    fetch_error: Optional[str] = None


def _preferred_basis(rail: geo.RailData) -> str:
    if rail.name_matched:
        return "way-name"
    if any(rail.preferred):
        return "tags"
    return "none"


def _prepare_leg_task(
    source: RailSource,
    leg: Leg,
    step_m: float,
    detour_ratio: float,
    jump_radius_km: float,
    corridor_km: Optional[float] = None,
) -> LegTask:
    if leg.suspect_reason is not None:
        return LegTask(leg, None, step_m, detour_ratio, jump_radius_km, corridor_km)
    try:
        rail = rail_data_for_leg(source, leg, corridor_km)
    except Exception as exc:  # 取数失败不该带走整个进程池
        return LegTask(
            leg,
            None,
            step_m,
            detour_ratio,
            jump_radius_km,
            corridor_km,
            fetch_error=f"fetch_failed: {exc}",
        )
    return LegTask(leg, rail, step_m, detour_ratio, jump_radius_km, corridor_km)


def _leg_tasks(
    source: RailSource, legs: Iterable[Leg], args: argparse.Namespace
) -> Iterator[LegTask]:
    """惰性取数：取一段发一段，不在内存里攒整轮的数据。"""
    for leg in legs:
        yield _prepare_leg_task(
            source, leg, args.step_m, args.detour_ratio, args.jump_radius_km
        )


def _plan_leg_task(task: LegTask) -> LegResult:
    """worker 侧：只做 corridor 过滤、构图与寻路，不碰任何 I/O。"""
    leg = task.leg
    if leg.suspect_reason is not None:
        return LegResult(leg, geo.LegPlan(ok=False, reason=leg.suspect_reason))
    if task.fetch_error is not None or task.rail is None:
        return LegResult(
            leg, geo.LegPlan(ok=False, reason=task.fetch_error or "fetch_failed")
        )
    rail = task.rail
    plan = geo.plan_leg_with_fallback(
        leg.start,
        leg.end,
        rail,
        leg.profile,
        mileage_km=leg.mileage_km,
        step_m=task.step_m,
        detour_ratio=task.detour_ratio,
        jump_radius_km=task.jump_radius_km,
        corridor_km=task.corridor_km,
    )
    return LegResult(leg, plan, _preferred_basis(rail))


def _retry_wide_failures(
    source: RailSource,
    results: List[LegResult],
    args: argparse.Namespace,
    plan_batch,
) -> List[LegResult]:
    """默认走廊失败的段放宽走廊重试。

    取数仍然在父进程（worker 没有数据源），但**规划跟着第二批任务回到进程池**：宽走廊
    的图大、Yen 枚举慢，几十段串行要十几分钟。每个失败段按 `WIDE_CORRIDOR_FACTORS`
    生成 1~2 个任务，收集后按 factor 顺序取第一条「可信」的结果（与
    `plan_leg_with_source` 的接受规则一致，见 `_wide_attempt_is_credible`）。
    """
    retry_tasks: List[LegTask] = []
    owners: List[int] = []
    for index, result in enumerate(results):
        plan = result.plan
        if plan.ok or plan.reason.split(":")[0] not in WIDE_RETRY_REASONS:
            continue
        base_km = geo.corridor_km_for(result.leg.start, result.leg.end)
        for factor in WIDE_CORRIDOR_FACTORS:
            width = min(WIDE_CORRIDOR_MAX_KM, base_km * factor)
            if width <= base_km * 1.0001:  # 已经在上限上，再放宽没有意义
                break
            retry_tasks.append(
                _prepare_leg_task(
                    source,
                    result.leg,
                    args.step_m,
                    args.detour_ratio,
                    args.jump_radius_km,
                    corridor_km=width,
                )
            )
            owners.append(index)

    if not retry_tasks:
        return results

    retried = plan_batch(retry_tasks)
    by_leg: Dict[int, List[LegResult]] = {}
    for index, item in zip(owners, retried):
        by_leg.setdefault(index, []).append(item)

    for index, items in by_leg.items():
        for item in items:  # 已按 factor 顺序排好
            if _wide_attempt_is_credible(item.plan, results[index].leg):
                results[index] = item
                break
    return results


def _finish_planning(
    source: RailSource,
    results: List[LegResult],
    args: argparse.Namespace,
    plan_batch,
) -> List[LegResult]:
    """收尾：宽走廊重试并报数。`plan_batch` 由调用方按单进程/进程池给。"""
    retry_candidates = [
        item
        for item in results
        if not item.plan.ok and item.plan.reason.split(":")[0] in WIDE_RETRY_REASONS
    ]
    if retry_candidates:
        print(f"  宽走廊重试   : {len(retry_candidates)} 段", flush=True)
    before = sum(1 for item in results if item.plan.ok)
    results = _retry_wide_failures(source, results, args, plan_batch)
    recovered = sum(1 for item in results if item.plan.ok) - before
    if recovered:
        print(f"  宽走廊救回   : {recovered} 段", flush=True)
    return results


def _progress(results: Iterable[LegResult], total: int) -> Iterator[LegResult]:
    """原样转发结果，顺便每 25 段报一次进度（父进程里跑，不占 worker）。"""
    done = 0
    kept = 0
    for result in results:
        done += 1
        kept += 1 if result.plan.ok else 0
        if done % 25 == 0 or done == total:
            print(f"  [{done}/{total}] 成功 {kept}", flush=True)
        yield result


# --------------------------------------------------------------------------
# 写库
# --------------------------------------------------------------------------

# 输出库的 schema 版本，写进 meta 与 PRAGMA user_version。v2 起 tracks 多了四个诊断列、
# 并新增 track_lines（折线的线路构成）。App 按列名 SELECT，加列加法对它无影响。
SCHEMA_VERSION = 2

SCHEMA = """
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE tracks (
  route_name      TEXT NOT NULL,
  from_station    TEXT NOT NULL,
  to_station      TEXT NOT NULL,
  profile         TEXT NOT NULL,
  polyline        BLOB NOT NULL,   -- gzip(JSON([[lat,lon], ...]))，WGS84
  point_count     INTEGER NOT NULL,
  length_km       REAL NOT NULL,
  mileage_km      REAL,
  mileage_error_km REAL,
  -- 贴目标线的里程占比（名字匹配；走廊里没有同名 way 的高铁腿用 OSM 等级标签），
  -- 与选路时用的是同一个数
  preferred_ratio REAL,
  -- 折线由几段拼成（= track_lines 的行数）。注意**不是「换了几条线」**：无名 way
  -- （站场股道、少数没标名字的联络线）也算一段，而 OSM 里正线常被短的无名 way 打断，
  -- 于是一条线跑到底的段也可能有几十。想数真正的换线次数用
  -- `SELECT COUNT(DISTINCT line_name) FROM track_lines WHERE line_name <> '未命名'`。
  line_count      INTEGER,
  -- 登乘跳：折线首尾「站坐标 → 目标线上车点」那两段直线的合计（km），每段各自不超
  -- 过 --jump-radius-km，所以这个数最大到 2×半径；0 表示两端都是同分量吸附、没跳
  board_jump_km   REAL,
  -- 偏好集怎么来的：tags / way-name / none（见 LegResult.preferred_basis）
  preferred_basis TEXT,
  PRIMARY KEY (route_name, from_station, to_station)
);
-- 每段折线由哪几条线路拼成、各多少公里，按顺序一行一段。用它可以直接查
-- 「这段在哪儿换了线」。线路名取 OSM way 的 name；无名段写「未命名」。
--
-- 不塞进 tracks 的一列 JSON 里：这张表要看的是「一次查询回答一类问题」
-- （某条线被走了多少次、哪个枢纽换线最多），JSON 列答不了。
CREATE TABLE track_lines (
  route_name   TEXT NOT NULL,
  from_station TEXT NOT NULL,
  to_station   TEXT NOT NULL,
  seq          INTEGER NOT NULL,   -- 从 0 开始的段序
  line_name    TEXT NOT NULL,
  length_km    REAL NOT NULL,
  PRIMARY KEY (route_name, from_station, to_station, seq)
);
CREATE TABLE failures (
  route_name    TEXT NOT NULL,
  from_station  TEXT NOT NULL,
  to_station    TEXT NOT NULL,
  reason        TEXT NOT NULL,
  length_km     REAL,
  mileage_km    REAL,
  mileage_error_ratio REAL,
  PRIMARY KEY (route_name, from_station, to_station)
);
-- 管线解析出的站坐标（OSM 为主、CSV 兜底）。App 优先用它标站，才能保证
-- 标记位置与折线端点一致——coordinates.csv 有 36 段同名异地错配。
--
-- 坐标为 NULL 表示「这个站有，但管线判定它没有可信坐标」（前后站里程对不上，
-- 见 discard_implausible_station_coordinates）。这与「表里没有这一行」是两回事：
-- 没有行时 App 可以退回 coordinates.csv，而 NULL 行必须让 App 一并丢弃 CSV 里
-- 的同名值——那正是被舍掉的那个错坐标。
CREATE TABLE stations (
  station_name TEXT PRIMARY KEY,
  latitude     REAL,
  longitude    REAL
);
"""


def encode_polyline(points: Sequence[geo.Coord]) -> bytes:
    payload = json.dumps(
        [[round(lat, 5), round(lon, 5)] for lat, lon in points],
        separators=(",", ":"),
    ).encode("utf-8")
    # mtime=0：gzip 头默认带当前时间，同一份输入重跑两次也会得到不同的字节，
    # 这个库是进仓库的构建产物，只有确定性的输出才能靠 diff 看出到底改了什么。
    return gzip.compress(payload, compresslevel=9, mtime=0)


def station_rows(
    index: StationCoordinateIndex,
    legs: Sequence[Leg],
    discarded: Sequence[str] = (),
) -> List[Tuple[str, Optional[float], Optional[float]]]:
    """枚举出的段用到的站名 → 已解析坐标，供 App 标记车站。

    只导出真正被绘制到的站（段的两个端点），没被任何段用到的站不必塞进包里。
    原始站名照写，App 侧会按同样的归一化规则再查一次。

    [discarded] 里的站写成**坐标为 NULL** 的行：App 见到 NULL 行就不许退回
    coordinates.csv，否则那个被舍掉的错坐标会从 CSV 里原样回来。
    """
    rows: Dict[str, Tuple[str, Optional[float], Optional[float]]] = {
        name: (name, None, None) for name in discarded
    }
    for leg in legs:
        for name in (leg.from_station, leg.to_station):
            if name in rows:
                continue
            coordinate = index.find(name)
            if coordinate is not None:
                rows[name] = (name, coordinate[0], coordinate[1])
    return list(rows.values())


def write_database(
    out_path: Path,
    results: Sequence[LegResult],
    meta: Dict[str, str],
    stations: Sequence[Tuple[str, Optional[float], Optional[float]]] = (),
) -> Tuple[int, int, int]:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path.exists():
        out_path.unlink()

    connection = sqlite3.connect(out_path)
    try:
        connection.executescript(SCHEMA)
        ok_count = 0
        failure_count = 0
        total_bytes = 0
        for result in sorted(results, key=lambda item: item.leg.key()):
            leg = result.leg
            plan = result.plan
            if plan.ok:
                polyline = encode_polyline(plan.polyline)
                total_bytes += len(polyline)
                runs = list(plan.line_runs)
                # 必须写列名：schema 加列后位置式 VALUES 会当场炸
                connection.execute(
                    "INSERT OR REPLACE INTO tracks ("
                    " route_name, from_station, to_station, profile, polyline,"
                    " point_count, length_km, mileage_km, mileage_error_km,"
                    " preferred_ratio, line_count, board_jump_km, preferred_basis"
                    ") VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (
                        leg.route_name,
                        leg.from_station,
                        leg.to_station,
                        leg.profile,
                        polyline,
                        len(plan.polyline),
                        plan.length_km,
                        plan.mileage_km,
                        plan.mileage_error_km,
                        plan.preferred_ratio,
                        len(runs),
                        plan.board_jump_km,
                        result.preferred_basis,
                    ),
                )
                connection.executemany(
                    "INSERT OR REPLACE INTO track_lines ("
                    " route_name, from_station, to_station, seq, line_name, length_km"
                    ") VALUES (?,?,?,?,?,?)",
                    (
                        (
                            leg.route_name,
                            leg.from_station,
                            leg.to_station,
                            seq,
                            name,
                            length,
                        )
                        for seq, (name, length) in enumerate(runs)
                    ),
                )
                ok_count += 1
            else:
                connection.execute(
                    "INSERT OR REPLACE INTO failures VALUES (?,?,?,?,?,?,?)",
                    (
                        leg.route_name,
                        leg.from_station,
                        leg.to_station,
                        plan.reason,
                        plan.length_km or None,
                        plan.mileage_km,
                        plan.mileage_error_ratio,
                    ),
                )
                failure_count += 1

        connection.executemany(
            "INSERT OR REPLACE INTO stations VALUES (?,?,?)", stations
        )

        for key, value in meta.items():
            connection.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (key, str(value)))
        # 给别的程序（App、排查脚本）一个不用读 meta 就能问的版本号
        connection.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
        connection.commit()
    finally:
        connection.close()
    return ok_count, failure_count, total_bytes


# --------------------------------------------------------------------------
# 主流程
# --------------------------------------------------------------------------


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="离线生成站间轨道折线（app/assets/db/rail_tracks.db）",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--routes-db", type=Path, default=DEFAULT_ROUTES_DB)
    parser.add_argument("--coordinates", type=Path, default=DEFAULT_COORDINATES)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE)
    parser.add_argument("--route", action="append", dest="routes", metavar="NAME",
                        help="只处理指定线路（可重复；「线/铁路」后缀可省略）")
    parser.add_argument("--source", choices=["overpass", "pbf"], default="pbf",
                        help="铁路网数据来源；pbf 为本地整网读取（推荐），overpass 为在线取数")
    parser.add_argument("--pbf", type=Path, default=None,
                        help=f"--source pbf 的 OSM 文件路径（默认 {DEFAULT_PBF}）")
    parser.add_argument("--overpass-endpoint", action="append", dest="overpass_endpoints",
                        metavar="URL",
                        help="覆盖 Overpass 端点（可重复；缺省轮流用内置镜像列表）")
    parser.add_argument("--workers", type=int, default=os.cpu_count() or 4,
                        help="并行规划的进程数（默认 = 逻辑 CPU 数）；PBF 由父进程读一遍，"
                             "worker 只拿走廊数据，内存占用与进程数基本无关")
    parser.add_argument("--step-m", type=float, default=400.0, help="折线重采样步长（米）")
    parser.add_argument("--detour-ratio", type=float, default=geo.DEFAULT_DETOUR_RATIO,
                        help="折线实长相对起终点直线距离的倍率上限，超出则记为失败"
                             "（客里表站坐标失真导致的绕路）")
    parser.add_argument("--jump-radius-km", type=float, default=geo.DEFAULT_JUMP_RADIUS_KM,
                        help="站场与目标正线拓扑断开时的「登乘跳」半径（km）；"
                             "0 关闭跳线、退回只认同连通分量的吸附")
    parser.add_argument("--limit", type=int, help="只处理前 N 段（调试用）")
    parser.add_argument("--apply", action="store_true",
                        help="真正联网取数并写库；缺省只打印计划")
    parser.add_argument("--stub", action="store_true",
                        help="只写一个空库（schema 正确、0 条折线），"
                             "供尚未跑过管线时能构建 App；不需要 --apply")
    return parser.parse_args(argv)


def print_enumeration(stats: EnumerationStats, legs_total: int) -> None:
    profiles = stats.profile_counts()
    print(f"线路           : {stats.route_count}")
    print(f"车站行         : {stats.station_rows}（无坐标 {stats.missing_station_rows}）")
    print(f"可用坐标车站   : {stats.located_stations}")
    print(f"相邻同坐标合并 : {stats.collided_pairs}")
    print(f"站间段         : {len(stats.legs)}"
          + (f"（已按 --limit 截断，全量 {legs_total}）" if len(stats.legs) != legs_total else ""))
    print(f"  高铁/城际    : {profiles.get(geo.HSR, 0)}")
    print(f"  普速         : {profiles.get(geo.CONVENTIONAL, 0)}")
    with_mileage = sum(1 for leg in stats.legs if leg.mileage_km)
    print(f"  带里程记录   : {with_mileage} / {len(stats.legs)}")
    if stats.suspect_legs:
        print(f"  坐标不可信   : {stats.suspect_legs}（跳过取数，记为失败、App 回退直线）")


def stations_context_of(args: argparse.Namespace) -> Optional[Tuple[Path, Path]]:
    """消歧车站坐标所需的两份输入；没有它们就只能按站名 first-wins。"""
    return (args.routes_db, args.coordinates)


def build_source(args: argparse.Namespace) -> RailSource:
    if args.source == "pbf":
        return PbfRailSource(
            args.cache_dir,
            args.pbf or DEFAULT_PBF,
            stations_context=stations_context_of(args),
        )
    return OverpassRailSource(args.cache_dir, args.overpass_endpoints or OVERPASS_ENDPOINTS)


def build_coordinates(
    args: argparse.Namespace, stations: Optional[OsmStationSet]
) -> Tuple[StationCoordinateIndex, str]:
    """coordinates.csv 为基线，OSM 车站校正并补缺；没有 OSM 数据时只用 CSV。

    其中 [OsmStationSet.verified]（经线路消歧确认的坐标）优先级最高，能越过 30km
    守卫——CSV 错、OSM 对且相距上千公里的站只能靠它救回来。见
    [StationCoordinateIndex.from_sources]。
    """
    if stations:
        return (
            StationCoordinateIndex.from_sources(
                stations.stations, args.coordinates, stations.verified
            ),
            f"{args.coordinates.name} 为基线 + OSM 车站 {len(stations)} 个键"
            f"就近校正（{OSM_TRUST_RADIUS_KM:.0f}km 内）并补缺"
            + (
                f"，另有 {len(stations.verified)} 个键经线路消歧确认"
                if stations.verified
                else ""
            ),
        )
    reason = f"仅 {args.coordinates.name}"
    if args.source == "pbf":
        reason += "（尚无 OSM 车站缓存，跑一次 --source pbf --apply 即会生成）"
    return StationCoordinateIndex.from_csv(args.coordinates), reason


def main(argv: Optional[Sequence[str]] = None) -> int:
    _utf8_stdout()
    args = parse_args(argv)
    started = time.time()

    source: Optional[RailSource] = None

    def get_source() -> RailSource:
        """惰性构造并复用：读 PBF 要几十秒到几分钟（视机器而定），绝不能因为枚举
        坐标再读一遍。"""
        nonlocal source
        if source is None:
            source = build_source(args)
        return source

    stations = load_osm_stations(args.cache_dir) if args.source == "pbf" else None
    if stations is None and args.source == "pbf" and args.apply and not args.stub:
        # 反正待会儿要读整网，顺手把车站坐标缓存出来给后续 dry run 用。
        built = get_source()
        stations = OsmStationSet(
            stations=built.station_coordinates(),
            verified=built.verified_stations(),
        )
        fixes = built.station_fixes()
    else:
        # 吃缓存时不读 PBF，也就重算不出清单了，读落盘的那份。
        fixes = load_station_fixes(args.cache_dir)

    coordinates, coordinate_source = build_coordinates(args, stations)
    print(f"坐标索引       : {len(coordinates)} 个键（{coordinate_source}）")
    print_station_fixes(fixes)

    # 消歧之后仍对不上里程的站，坐标本身就不可信：舍去。之后 enumerate_legs 会把
    # 它们当作无坐标站跳过、桥接前后两站——与既有的无坐标站行为完全一致。
    discarded = discard_implausible_station_coordinates(coordinates, args.routes_db)
    print_discarded_stations(discarded)

    full = enumerate_legs(args.routes_db, coordinates, args.routes, args.limit)
    print_enumeration(full, full.legs_total)

    if args.stub:
        write_database(
            args.out,
            [],
            {
                "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                "source": "stub",
                "schema_version": SCHEMA_VERSION,
                "legs_total": "0",
                "legs_ok": "0",
                "legs_failed": "0",
            },
        )
        print(f"\n已写入空库（0 条折线）：{args.out}")
        print("App 侧会因此全部回退为站间直线；正式数据请跑完整管线。")
        return 0

    if not args.apply:
        print("\n未指定 --apply，仅打印计划，不联网、不写文件。")
        return 0

    legs = full.legs
    if not legs:
        print("\n没有可处理的站间段。", file=sys.stderr)
        return 1

    source_name = PbfRailSource.name if args.source == "pbf" else OverpassRailSource.name
    print(f"\n数据源         : {source_name}（父进程读一遍，按段下发走廊数据）")
    print(f"并发           : {args.workers} 进程，重采样 {args.step_m:.0f} m")
    print()

    # 父进程读一遍 PBF（或建一次 Overpass 源）；worker 只拿数据、不再各自读盘。
    source = get_source()
    tasks = _leg_tasks(source, legs, args)
    if args.workers > 1:
        # 逐条分发而不是分块：段与段的耗时差得很远（短腿几十毫秒、长腿几秒），分块会让
        # 某几个 worker 拖着长块跑完、其余早就空转。`imap` 按需从生成器取任务，
        # 在途的走廊数据只有管道缓冲那么多。宽走廊重试复用同一个池。
        with multiprocessing.Pool(processes=args.workers) as pool:

            def plan_batch(batch: Iterable[LegTask]) -> List[LegResult]:
                return list(pool.imap(_plan_leg_task, batch, chunksize=1))

            finished = list(
                _progress(pool.imap(_plan_leg_task, tasks, chunksize=1), len(legs))
            )
            finished = _finish_planning(source, finished, args, plan_batch)
    else:

        def plan_batch(batch: Iterable[LegTask]) -> List[LegResult]:
            return [_plan_leg_task(task) for task in batch]

        finished = list(_progress((_plan_leg_task(task) for task in tasks), len(legs)))
        finished = _finish_planning(source, finished, args, plan_batch)
    ok_count = sum(1 for item in finished if item.plan.ok)
    reasons: Dict[str, int] = {}
    for item in finished:
        if not item.plan.ok:
            reason = item.plan.reason.split(":")[0]
            reasons[reason] = reasons.get(reason, 0) + 1
    # 普速腿里名字对不上任何 way 的段数：这些段没有名字证据，只按最短几何选路。数字
    # 一涨，说明线路库的线路名和 OSM 的 way 名开始分叉（要么补别名，要么查 OSM）。
    basis_counts: Dict[str, int] = {}
    for item in finished:
        basis_counts[item.preferred_basis] = basis_counts.get(item.preferred_basis, 0) + 1

    stations_out = station_rows(
        coordinates, legs, [name for name, _prev, _next in discarded]
    )
    meta = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "source": source_name,
        "step_m": f"{args.step_m:.0f}",
        "routing": (
            "按线路名选路：候选代价 = 长度 + 离线里程 × "
            f"{geo.OFF_NAME_PENALTY}；里程只记录、不参与选路"
        ),
        "detour_ratio": f"{args.detour_ratio}",
        "workers": args.workers,
        "legs_total": len(legs),
        "legs_ok": ok_count,
        "legs_failed": len(legs) - ok_count,
        "routes_total": full.route_count,
        "stations": len(stations_out),
        "coordinate_source": coordinate_source,
        # 影响结果的取数/算法口径，记下来才能分辨两份库是哪一套跑出来的。
        "way_filter": (
            "railway=rail；service=yard/siding 作为非 preferred 连接线保留；"
            "railway=abandoned/disused 且与本线严格同名的旧线只在第一遍结果不可信时"
            "作为第二遍的非 preferred 连接线"
        ),
        "snap_fallback": (
            "最近吸附点不通、走廊里没有偏好 way、贴线比例低于 "
            f"{geo.EXTRA_SNAP_PROFILE_FLOOR}，或最短候选超过直线距离 "
            f"{geo.EXTRA_SNAP_RATIO} 倍时，改试同分量的备用吸附点对；"
            "备用对只能绕环线时继续试下一对"
        ),
        "station_disambiguation": (
            f"同名候选按线路 way 就近消歧（半径 {LINE_SNAP_RADIUS_KM:.0f}km），"
            f"修正 {len(fixes)} 个站的坐标"
        ),
        "station_coordinate_discards": (
            f"前后站里程异常时舍去坐标（共 {len(discarded)} 个）；"
            f"它们在 stations 表里写成坐标为 NULL 的行，App 见到即不回退 CSV"
        ),
        "schema_version": SCHEMA_VERSION,
        # 偏好集的依据：线路名是主证据，OSM 标签只给名字落空的高铁腿兜底。查线位画错时先看这行。
        "preferred_basis": (
            "偏好集以线路名为准：line_match_key → line_base_key（去掉速度等级词）→ "
            "基本名前缀，三档递进、前一档命中即停；名字对上时高铁腿也只认同名 way，"
            "不再并入等级标签；走廊里一条同名 way 都没有时，高铁腿退回 OSM 的 "
            "highspeed/maxspeed 标签，普速腿偏好集为空、纯按几何选路"
        ),
        "line_aliases": ";".join(f"{alias}->{canonical}" for alias, canonical in geo.LINE_ALIASES),
        "line_class_words": ";".join(geo.LINE_CLASS_WORDS),
        "jump_radius_km": f"{args.jump_radius_km}",
        "board_jump": (
            "站场与目标正线拓扑断开时，允许吸附到半径内目标线上的节点"
            "（跨连通分量），该段直线计入折线；0 表示关闭"
        ),
    }

    written_ok, written_failed, total_bytes = write_database(
        args.out, finished, meta, stations_out
    )

    print("\n结果")
    print(f"  成功         : {ok_count} / {len(legs)}"
          f"（{ok_count / max(1, len(legs)) * 100:.1f}%）")
    if reasons:
        for reason, count in sorted(reasons.items(), key=lambda item: -item[1]):
            print(f"  失败 {reason:<20}: {count}")
    if basis_counts:
        summary = "，".join(
            f"{name} {basis_counts[name]}" for name in ("tags", "way-name", "none")
            if name in basis_counts
        )
        print(f"  偏好依据     : {summary}")
    jump_legs = sum(1 for item in finished if item.plan.ok and item.plan.board_jump_km > 0)
    if jump_legs:
        print(f"  登乘跳       : {jump_legs} 段（跨连通分量吸附到目标正线）")
    print(f"  折线体积     : {total_bytes / 1024 / 1024:.2f} MB（压缩后）")
    print(f"  输出         : {args.out}")
    print(f"  耗时         : {time.time() - started:.1f}s")
    if written_ok == 0:
        print("\n没有生成任何折线，请检查数据源与网络。", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
