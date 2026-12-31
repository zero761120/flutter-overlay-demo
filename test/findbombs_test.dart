import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:overlay_demo/findbombs.dart';
import 'package:overlay_demo/l10n/app_localizations.dart';
import 'package:overlay_demo/meowdoku.dart';

const List<int> kPage = <int>[38, 35, 43];
const List<int> kPit = <int>[23, 21, 27];
const List<int> kGreyA = <int>[110, 106, 117];
const List<int> kGreyB = <int>[124, 120, 132];
const List<int> kYellow = <int>[255, 212, 0];

/// 同一個黃，在廣色域手機以 Display P3 截圖、沒轉回 sRGB 時的數值（Sony 實機量到）。
const List<int> kYellowP3 = <int>[248, 214, 72];
const List<int> kRadar = <int>[30, 107, 255];

/// 遊戲的十二種格子底色。
const List<List<int>> kTints = <List<int>>[
  <int>[246, 167, 154],
  <int>[248, 201, 140],
  <int>[243, 226, 122],
  <int>[210, 166, 236],
  <int>[181, 227, 154],
  <int>[163, 227, 214],
  <int>[181, 224, 251],
  <int>[163, 194, 247],
  <int>[160, 138, 223],
  <int>[240, 179, 238],
  <int>[248, 188, 208],
  <int>[214, 203, 185],
];

/// 手排的 6×6：每個色塊都連成一片，粗細線都有。
const List<String> kSix = <String>[
  'AAABBB',
  'ACCBBD',
  'ACCEDD',
  'FCEEED',
  'FFFEDD',
  'FFFEEE',
];

List<List<int>> parse(List<String> rows) => rows
    .map((String r) => r.codeUnits.map((int c) => c - 65).toList())
    .toList();

/// n×n 的直條色塊，頂排與底排各借一格給左邊的鄰居，讓邊界不全是直線。每塊仍連成一片
/// （只會少掉一端的一格）。
List<List<int>> strips(int n) => <List<int>>[
  for (int r = 0; r < n; r++)
    <int>[
      for (int c = 0; c < n; c++)
        if (c > 0 && r == 0 && (c - 1).isEven)
          c - 1
        else if (c > 0 && r == n - 1 && (c - 1).isOdd)
          c - 1
        else
          c,
    ],
];

/// 把色塊編號照第一次出現的順序重新編，比較「分法」而不管編號。
List<List<int>> canonical(List<List<int>> regions) {
  final Map<int, int> ids = <int, int>{};
  return <List<int>>[
    for (final List<int> row in regions)
      <int>[for (final int v in row) ids.putIfAbsent(v, () => ids.length)],
  ];
}

class Screen {
  Screen({this.width = 1096, this.height = 2560, this.padding = 12})
    : rowBytes = width * 4 + padding {
    pixels = Uint8List(rowBytes * height);
    fill(0, 0, width, height, kPage);
  }

  final int width;
  final int height;
  final int padding;
  final int rowBytes;
  late final Uint8List pixels;

  List<int> get(int x, int y) {
    final int i = y * rowBytes + x * 4;
    return <int>[pixels[i], pixels[i + 1], pixels[i + 2]];
  }

  void set(int x, int y, List<int> rgb, [double alpha = 1]) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    final int i = y * rowBytes + x * 4;
    for (int k = 0; k < 3; k++) {
      pixels[i + k] = (rgb[k] * alpha + pixels[i + k] * (1 - alpha)).round();
    }
    pixels[i + 3] = 255;
  }

  void fill(int x0, int y0, int x1, int y1, List<int> rgb, [double a = 1]) {
    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        set(x, y, rgb, a);
      }
    }
  }

  void disc(double cx, double cy, double r, List<int> rgb, [double a = 1]) {
    for (int y = (cy - r).floor(); y <= (cy + r).ceil(); y++) {
      for (int x = (cx - r).floor(); x <= (cx + r).ceil(); x++) {
        if ((x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r) {
          set(x, y, rgb, a);
        }
      }
    }
  }
}

/// 照遊戲的畫法畫一張盤面：底色 → 叉 → 細線／粗線 → 外框 → 斜紋 → 雷達框 → 炸彈怪、
/// 土堆。[dpr] 決定線寬（遊戲裡細線 1dp、粗線與外框 3dp、雷達框 4dp）。
class Board {
  Board(
    this.regions, {
    this.dpr = 2.625,
    this.left = 42,
    this.top = 497,
    double? size,
  }) : size = size ?? 1012;

  final List<List<int>> regions;
  final double dpr;
  final double left;
  final double top;
  final double size;

  int get n => regions.length;
  double get cell => size / n;
  double x(int c) => left + cell * c;
  double y(int r) => top + cell * r;

  Set<(int, int)> crosses = <(int, int)>{};
  Set<(int, int)> faint = <(int, int)>{};
  Set<(int, int)> monsters = <(int, int)>{};
  Set<(int, int)> peeks = <(int, int)>{};
  Set<(int, int)> dirt = <(int, int)>{};
  Set<(int, int)> radar = <(int, int)>{};
  int? tape;

  /// 斜紋的黃色；換成 [kYellowP3] 模擬廣色域截圖。
  List<int> tapeYellow = kYellow;
  bool grey = false;

  /// 故意畫成細線的粗線：(r, c, true) 是 (r, c) 右邊那條，(r, c, false) 是下面那條。
  Set<(int, int, bool)> forceThin = <(int, int, bool)>{};

  /// 整條不畫的格線（第 k 條，直的橫的都不畫）：模擬一條線完全量不到。
  int? eraseLine;

  void draw(Screen s) {
    for (int r = 0; r < n; r++) {
      for (int c = 0; c < n; c++) {
        final List<int> rgb = grey
            ? ((r + c).isEven ? kGreyB : kGreyA)
            : kTints[regions[r][c] % kTints.length];
        s.fill(
          x(c).round(),
          y(r).round(),
          x(c + 1).round(),
          y(r + 1).round(),
          rgb,
        );
      }
    }
    if (grey) {
      _lines(s, thinOnly: true);
      _frame(s);
      return;
    }
    for (final (int r, int c) in crosses) {
      _cross(s, r, c, 0.55);
    }
    for (final (int r, int c) in faint) {
      _cross(s, r, c, 0.2);
    }
    _lines(s);
    _frame(s);
    if (tape != null) {
      for (int r = 0; r < n; r++) {
        for (int c = 0; c < n; c++) {
          if (regions[r][c] == tape && !monsters.contains((r, c))) {
            _tape(s, r, c);
          }
        }
      }
    }
    for (final (int r, int c) in radar) {
      final double inset = 3 * dpr, w = 4 * dpr;
      final int x0 = (x(c) + inset - w / 2).round(),
          x1 = (x(c + 1) - inset + w / 2).round();
      final int y0 = (y(r) + inset - w / 2).round(),
          y1 = (y(r + 1) - inset + w / 2).round();
      final int t = w.round();
      s.fill(x0, y0, x1, y0 + t, kRadar);
      s.fill(x0, y1 - t, x1, y1, kRadar);
      s.fill(x0, y0, x0 + t, y1, kRadar);
      s.fill(x1 - t, y0, x1, y1, kRadar);
    }
    for (final (int r, int c) in monsters) {
      _monster(s, r, c, 1);
    }
    for (final (int r, int c) in peeks) {
      _monster(s, r, c, 0.55);
    }
    for (final (int r, int c) in dirt) {
      final double cx = x(c) + cell / 2, cy = y(r) + cell * 0.55;
      s.disc(cx, cy, cell * 0.3, const <int>[60, 40, 25]);
      s.disc(cx, cy, cell * 0.3 - 2, const <int>[140, 95, 55]);
      s.disc(cx + cell * 0.05, cy - cell * 0.1, cell * 0.08, const <int>[
        190,
        140,
        90,
      ]);
    }
  }

  void _lines(Screen s, {bool thinOnly = false}) {
    final double thin = math.max(1, dpr), thick = 3 * dpr;
    for (int r = 0; r < n; r++) {
      for (int c = 0; c < n; c++) {
        if (c < n - 1 && c + 1 != eraseLine) {
          final bool t =
              !thinOnly &&
              regions[r][c] != regions[r][c + 1] &&
              !forceThin.contains((r, c, true));
          final double w = t ? thick : thin, cx = x(c + 1);
          s.fill(
            (cx - w / 2).round(),
            y(r).round(),
            (cx + w / 2).round(),
            y(r + 1).round(),
            kPit,
            t ? 1 : 0.35,
          );
        }
        if (r < n - 1 && r + 1 != eraseLine) {
          final bool t =
              !thinOnly &&
              regions[r][c] != regions[r + 1][c] &&
              !forceThin.contains((r, c, false));
          final double w = t ? thick : thin, cy = y(r + 1);
          s.fill(
            x(c).round(),
            (cy - w / 2).round(),
            x(c + 1).round(),
            (cy + w / 2).round(),
            kPit,
            t ? 1 : 0.35,
          );
        }
      }
    }
  }

  void _frame(Screen s) {
    final double w = 3 * dpr;
    final int l = (left - w / 2).round(), t = (top - w / 2).round();
    final int r = (left + size + w / 2).round(),
        b = (top + size + w / 2).round();
    final int k = w.round();
    s.fill(l, t, r, t + k, kPit);
    s.fill(l, b - k, r, b, kPit);
    s.fill(l, t, l + k, b, kPit);
    s.fill(r - k, t, r, b, kPit);
  }

  void _cross(Screen s, int r, int c, double alpha) {
    final double cx = x(c) + cell / 2, cy = y(r) + cell / 2, half = cell * 0.18;
    final double stroke = cell * 0.035;
    final Set<(int, int)> hit = <(int, int)>{};
    for (double t = -half; t <= half; t += 0.5) {
      for (final double sign in <double>[1, -1]) {
        final double px = cx + t, py = cy + sign * t;
        for (int yy = (py - stroke).floor(); yy <= (py + stroke).ceil(); yy++) {
          for (
            int xx = (px - stroke).floor();
            xx <= (px + stroke).ceil();
            xx++
          ) {
            if ((xx - px) * (xx - px) + (yy - py) * (yy - py) <=
                stroke * stroke) {
              hit.add((xx, yy));
            }
          }
        }
      }
    }
    for (final (int xx, int yy) in hit) {
      s.set(xx, yy, kPit, alpha);
    }
  }

  /// 黃黑斜紋，鋪在整格的外圈（含格子邊上那半條線），內緣約一成三。
  void _tape(Screen s, int r, int c) {
    final int x0 = x(c).round(), x1 = x(c + 1).round();
    final int y0 = y(r).round(), y1 = y(r + 1).round();
    final int band = (cell * 0.13).round();
    final double stripe = cell * 0.07;
    // 範圍是整格，所以格子邊上那條線屬於這一格的半邊也會被蓋掉（實機就是這樣）。
    for (int yy = y0; yy < y1; yy++) {
      for (int xx = x0; xx < x1; xx++) {
        final bool ring =
            xx < x0 + band ||
            xx >= x1 - band ||
            yy < y0 + band ||
            yy >= y1 - band;
        if (ring) {
          s.set(
            xx,
            yy,
            ((xx + yy) / stripe).floor().isEven ? tapeYellow : kPit,
          );
        }
      }
    }
  }

  /// 黑色圓身、中間一大塊彩色的臉。臉的大小照實機量到的「實心黑」比例校準：實機 7～12%，
  /// 這裡約一成。臉畫小的話黑太多，門檻改高了測試也抓不到。
  void _monster(Screen s, int r, int c, double alpha) {
    final double cx = x(c) + cell / 2, cy = y(r) + cell * 0.55;
    s.disc(cx, cy, cell * 0.3, const <int>[12, 12, 14], alpha);
    s.disc(cx, cy, cell * 0.22, const <int>[230, 80, 60], alpha);
  }
}

/// 托盤（2026-12-03 起）與它最外圈的細亮邊。
const List<int> kTray = <int>[56, 52, 63];
const List<int> kTrayEdge = <int>[72, 68, 78];
const List<int> kWhite = <int>[255, 255, 255];

/// 亮起的立體道具鈕：表面上淺下深的漸層（廣色域截圖沒轉回 sRGB 時是後面兩個）。
const List<int> kLitTop = <int>[255, 229, 102];
const List<int> kLitTopP3 = <int>[251, 230, 122];

List<int> mix(List<int> a, List<int> b, double t) => <int>[
  for (int k = 0; k < 3; k++) (a[k] + (b[k] - a[k]) * t).round(),
];

/// 照 2026-12-03 起的畫法畫盤面：托盤 → 每格的縫（那個顏色的深色）與方塊（凸起的上亮下暗、
/// 下緣一條厚度；已經找到炸彈怪的顏色、挖開的格子平貼）→ 白叉、雷達的藍叉 → 騎在格線上的
/// 斜紋 → 炸彈怪、土堆。色塊之間沒有黑線。比例照遊戲的 `paintTile`。
class TileBoard {
  TileBoard(
    this.regions, {
    this.dpr = 2.625,
    this.left = 42,
    this.top = 721,
    double? size,
    this.tray = 6,
  }) : size = size ?? 1012;

  final List<List<int>> regions;
  final double dpr;
  final double left;
  final double top;
  final double size;

  /// 托盤露出幾 dp：6，或用手勢返回的手機上的 14（2026-12-31 起，格子縮進來，[left]、[top]、
  /// [size] 都是格子的）。
  final double tray;

  int get n => regions.length;
  double get cell => size / n;
  double x(int c) => left + cell * c;
  double y(int r) => top + cell * r;

  /// 已經找到炸彈怪的色塊：整塊平貼。
  Set<int> solved = <int>{};
  Set<(int, int)> crosses = <(int, int)>{};
  Set<(int, int)> faint = <(int, int)>{};
  Set<(int, int)> scanned = <(int, int)>{};
  Set<(int, int)> monsters = <(int, int)>{};
  Set<(int, int)> dirt = <(int, int)>{};
  int? tape;
  List<int> tapeYellow = kYellow;

  List<int> tint(int r, int c) => kTints[regions[r][c] % kTints.length];

  void draw(Screen s) {
    final double t = tray * dpr;
    s.fill((left - t).round(), (top - t).round(), (left + size + t).round(), (top + size + t).round(), kTrayEdge);
    s.fill((left - t + dpr).round(), (top - t + dpr).round(), (left + size + t - dpr).round(), (top + size + t - dpr).round(), kTray);
    for (int r = 0; r < n; r++) {
      for (int c = 0; c < n; c++) {
        final List<int> base = tint(r, c);
        s.fill(x(c).round(), y(r).round(), x(c + 1).round(), y(r + 1).round(), mix(base, kPit, 0.2));
        final double inset = math.max(0.75 * dpr, cell * 0.018);
        final int x0 = (x(c) + inset).round(), x1 = (x(c + 1) - inset).round();
        final int y0 = (y(r) + inset).round(), y1 = (y(r + 1) - inset).round();
        final bool flat = solved.contains(regions[r][c]) || monsters.contains((r, c)) || dirt.contains((r, c));
        if (flat) {
          s.fill(x0, y0, x1, y1, mix(base, kPit, 0.04));
          continue;
        }
        s.fill(x0, y0, x1, y1, mix(base, kPit, 0.13));
        final int faceBottom = (y(r + 1) - inset - cell * 0.06).round();
        for (int yy = y0; yy < faceBottom; yy++) {
          final double k = ((yy - y0) / ((faceBottom - y0) * 0.7)).clamp(0.0, 1.0);
          s.fill(x0, yy, x1, yy + 1, mix(mix(base, kWhite, 0.4), base, k));
        }
      }
    }
    for (final (int r, int c) in crosses) {
      _cross(s, r, c, mix(tint(r, c), kPit, 0.45), kWhite, 1);
    }
    for (final (int r, int c) in faint) {
      _cross(s, r, c, mix(tint(r, c), kPit, 0.45), kWhite, 0.6);
    }
    for (final (int r, int c) in scanned) {
      _cross(s, r, c, kWhite, kRadar, 1);
    }
    if (tape != null) _tape(s);
    for (final (int r, int c) in monsters) {
      final double cx = x(c) + cell / 2, cy = y(r) + cell * 0.55;
      s.disc(cx, cy, cell * 0.3, const <int>[12, 12, 14]);
      s.disc(cx, cy, cell * 0.22, const <int>[230, 80, 60]);
    }
    for (final (int r, int c) in dirt) {
      final double cx = x(c) + cell / 2, cy = y(r) + cell * 0.55;
      s.disc(cx, cy, cell * 0.3, const <int>[60, 40, 25], 0.5);
      s.disc(cx, cy, cell * 0.3 - 2, const <int>[140, 95, 55], 0.5);
    }
  }

  /// 叉：先畫一圈 [edge]，再畫 [body]（遊戲裡白叉外圍是那個顏色的深色、雷達的是白邊藍叉）。
  void _cross(Screen s, int r, int c, List<int> edge, List<int> body, double alpha) {
    final double cx = x(c) + cell / 2, cy = y(r) + cell * 0.47, half = cell * 0.15;
    for (final (double stroke, List<int> rgb) in <(double, List<int>)>[(cell * 0.075, edge), (cell * 0.05, body)]) {
      final Set<(int, int)> hit = <(int, int)>{};
      for (double t = -half; t <= half; t += 0.5) {
        for (final double sign in <double>[1, -1]) {
          final double px = cx + t, py = cy + sign * t;
          for (int yy = (py - stroke).floor(); yy <= (py + stroke).ceil(); yy++) {
            for (int xx = (px - stroke).floor(); xx <= (px + stroke).ceil(); xx++) {
              if ((xx - px) * (xx - px) + (yy - py) * (yy - py) <= stroke * stroke) hit.add((xx, yy));
            }
          }
        }
      }
      for (final (int xx, int yy) in hit) {
        s.set(xx, yy, rgb, alpha);
      }
    }
  }

  /// 斜紋：格子寬的一成，騎在色塊外圍的格線上；貼著盤面邊緣的那段整條收在盤面裡。
  void _tape(Screen s) {
    final double w = cell * 0.1, stripe = cell * 0.12;
    bool inside(int r, int c) => r >= 0 && c >= 0 && r < n && c < n && regions[r][c] == tape;
    void band(double x0, double y0, double x1, double y1) {
      for (int yy = y0.round(); yy < y1.round(); yy++) {
        for (int xx = x0.round(); xx < x1.round(); xx++) {
          s.set(xx, yy, ((xx + yy) / stripe).floor().isEven ? tapeYellow : kPit);
        }
      }
    }

    for (int r = 0; r < n; r++) {
      for (int c = 0; c < n; c++) {
        if (regions[r][c] != tape) continue;
        final double l = x(c), rt = x(c + 1), tp = y(r), bt = y(r + 1);
        if (!inside(r - 1, c)) r == 0 ? band(l, tp, rt, tp + w) : band(l - w / 2, tp - w / 2, rt + w / 2, tp + w / 2);
        if (!inside(r + 1, c)) r == n - 1 ? band(l, bt - w, rt, bt) : band(l - w / 2, bt - w / 2, rt + w / 2, bt + w / 2);
        if (!inside(r, c - 1)) c == 0 ? band(l, tp, l + w, bt) : band(l - w / 2, tp - w / 2, l + w / 2, bt + w / 2);
        if (!inside(r, c + 1)) c == n - 1 ? band(rt - w, tp, rt, bt) : band(rt - w / 2, tp - w / 2, rt + w / 2, bt + w / 2);
      }
    }
  }

  /// 立體的道具鈕，亮起時：表面（盤面下方 [from]～[from]＋52dp；寬托盤再往下 14dp）上淺下深的黃，
  /// 底下一條深色的厚度。
  void litButton(Screen s, {List<int> topColor = kLitTop, List<int> bottomColor = kYellow, double from = 58}) {
    final int x0 = (left + size * 0.66).round(), x1 = (left + size * 0.9).round();
    final double at = tray > 6 ? from + tray : from;
    final int faceTop = (top + size + at * dpr).round(), faceBottom = (top + size + (at + 52) * dpr).round();
    s.fill(x0, faceTop + (4 * dpr).round(), x1, (top + size + (at + 56) * dpr).round(), const <int>[15, 14, 18]);
    for (int yy = faceTop; yy < faceBottom; yy++) {
      s.fill(x0, yy, x1, yy + 1, mix(topColor, bottomColor, (yy - faceTop) / (faceBottom - faceTop)));
    }
  }
}

Screen paintTiles(TileBoard b, {Screen? onto}) {
  final Screen s = onto ?? Screen();
  b.draw(s);
  return s;
}

/// 讀新畫法的盤面：分法跟畫的一樣、每格中心誤差在格寬的 5% 內。橫的格線連著方塊下緣的
/// 厚度（格寬的 6%），量到的線會往上偏約 3%（4×4 的大格子上有 7、8px），所以不用舊畫法的
/// 固定 2px；點格子時偏這一點不影響。
MeowdokuBoard expectTileReads(TileBoard b, {Screen? onto}) {
  final double tolerance = b.cell * 0.05;
  final MeowdokuBoard got = read(paintTiles(b, onto: onto));
  expect(got.size, b.n);
  expect(canonical(got.regions), canonical(b.regions));
  for (int c = 0; c < b.n; c++) {
    expect((got.colCenters[c] - (b.x(c) + b.cell / 2)).abs(), lessThanOrEqualTo(tolerance));
    expect((got.rowCenters[c] - (b.y(c) + b.cell / 2)).abs(), lessThanOrEqualTo(tolerance));
  }
  return got;
}

MeowdokuBoard read(Screen s) => readFindBombsBoard(
  s.pixels,
  width: s.width,
  height: s.height,
  rowBytes: s.rowBytes,
);

Screen paint(Board b, {Screen? onto}) {
  final Screen s = onto ?? Screen();
  b.draw(s);
  return s;
}

void expectReads(Board b, {Screen? onto}) {
  final MeowdokuBoard got = read(paint(b, onto: onto));
  expect(got.size, b.n);
  expect(canonical(got.regions), canonical(b.regions));
  for (int c = 0; c < b.n; c++) {
    expect(
      (got.colCenters[c] - (b.x(c) + b.cell / 2)).abs(),
      lessThanOrEqualTo(2),
    );
    expect(
      (got.rowCenters[c] - (b.y(c) + b.cell / 2)).abs(),
      lessThanOrEqualTo(2),
    );
  }
}

void main() {
  group('readFindBombsBoard', () {
    test('讀出 4、5、6、8～12 格的盤面', () {
      expectReads(Board(parse(kSix)));
      for (final int n in <int>[4, 5, 8, 9, 10, 11, 12]) {
        expectReads(Board(strips(n)));
      }
    });

    test('其他螢幕密度：線寬與格子大小跟著變（dpr 2～4）', () {
      expectReads(
        Board(strips(9), dpr: 2, left: 30, top: 380, size: 660),
        onto: Screen(width: 720, height: 1600),
      );
      expectReads(
        Board(strips(11), dpr: 3.5, left: 55, top: 640, size: 1330),
        onto: Screen(width: 1440, height: 3120),
      );
      // dpr 4：粗線 12px，找格線時兩側看的距離要跟著放大，否則量不出谷。
      for (final List<List<int>> regions in <List<List<int>>>[
        parse(kSix),
        strips(10),
      ]) {
        expectReads(
          Board(regions, dpr: 4, left: 64, top: 730, size: 1472),
          onto: Screen(width: 1600, height: 3500),
        );
      }
    });

    test('斜紋色塊佔滿最邊上一整欄／一整排：照樣數得出格數', () {
      // strips 的第 0 塊是最左一整欄（外加頂排一格）、最後一塊是最右一整欄；轉置後就是
      // 最上、最下一整排。斜紋不是粉彩色，盤面範圍會少掉一成多格，格數不能靠它算。
      for (final int n in <int>[6, 8, 10, 12]) {
        final List<List<int>> v = strips(n);
        final List<List<int>> h = <List<int>>[
          for (int r = 0; r < n; r++)
            <int>[for (int c = 0; c < n; c++) v[c][r]],
        ];
        for (final List<List<int>> regions in <List<List<int>>>[v, h]) {
          expectReads(Board(regions)..tape = 0);
          expectReads(Board(regions)..tape = n - 1);
        }
      }
    });

    test('格線位置用量的：每格中心誤差在 2px 內，可以直接拿來點', () {
      expectReads(Board(parse(kSix), left: 47.4, top: 503.7, size: 1001.3));
    });

    test('限時獎勵的斜紋不會把同一個色塊切開，也不會吃掉旁邊的粗線', () {
      for (int region = 0; region < 6; region++) {
        expectReads(Board(parse(kSix))..tape = region);
      }
      expectReads(Board(strips(11))..tape = 4);
    });

    test('少了一條格線：報數不出格數，不會用每隔幾條的線湊出較粗的格子', () {
      // 12×12 拿掉第 1 條：第 3、6、9 條剛好湊成 4×4，正中間（真格的中心）也沒有谷，
      // 只查正中間的話擋不到。
      final Board b = Board(strips(12))..eraseLine = 1;
      expect(
        () => read(paint(b)),
        throwsA(
          isA<FindBombsReadException>().having(
            (FindBombsReadException e) => e.failure,
            'failure',
            FindBombsReadFailure.gridMismatch,
          ),
        ),
      );
    });

    test('整欄、整排都打了叉：不會多出假的格線', () {
      final Board b = Board(parse(kSix))
        ..crosses = <(int, int)>{
          for (int k = 0; k < 6; k++) ...<(int, int)>{(k, 2), (3, k)},
        };
      expectReads(b);
      final Board c = Board(strips(11))
        ..crosses = <(int, int)>{
          for (int k = 0; k < 11; k++) ...<(int, int)>{(k, 5), (k, 6), (4, k)},
        };
      expectReads(c);
    });

    test('雷達框壓在斜紋格旁邊時，粗線只露出 1dp 也認得出來', () {
      // 斜紋蓋掉粗線在它那一側的一半，雷達框的外緣離格邊 1dp：中間只露出 1dp。用 dpr 2
      // 畫，露出 2px，跟低密度的手機一樣窄。
      for (final double dpr in <double>[2, 2.625]) {
        final Board b =
            Board(
                parse(kSix),
                dpr: dpr,
                left: dpr == 2 ? 30 : 42,
                top: dpr == 2 ? 380 : 497,
                size: dpr == 2 ? 660 : 1012,
              )
              ..tape =
                  2 // C
              ..radar = <(int, int)>{(1, 0), (2, 1), (1, 3), (3, 0)};
        expectReads(
          b,
          onto: dpr == 2 ? Screen(width: 720, height: 1600) : null,
        );
      }
    });

    test('玩到一半：叉、淡叉、炸彈怪、土堆、透視中的炸彈怪', () {
      final Board b = Board(parse(kSix))
        ..crosses = <(int, int)>{(0, 0), (3, 4), (5, 5)}
        ..faint = <(int, int)>{(0, 4), (0, 5), (1, 3)}
        ..monsters = <(int, int)>{(1, 4), (4, 1)}
        ..dirt = <(int, int)>{(2, 5), (5, 3)}
        ..peeks = <(int, int)>{(2, 1)};
      final MeowdokuBoard got = read(paint(b));
      expect(canonical(got.regions), canonical(b.regions));
      final Set<(int, int)> dug = <(int, int)>{
        for (int r = 0; r < 6; r++)
          for (int c = 0; c < 6; c++)
            if (got.cats[r][c]) (r, c),
      };
      // 透視照出來的還沒挖，算「沒有」，幫點才會去挖它。
      expect(dug, b.monsters);
    });

    test('按開始前的灰色蓋板：找不到盤面', () {
      expect(
        () => read(paint(Board(parse(kSix))..grey = true)),
        throwsA(
          isA<FindBombsReadException>().having(
            (FindBombsReadException e) => e.failure,
            'failure',
            FindBombsReadFailure.noGrid,
          ),
        ),
      );
    });

    test('彈窗的暗幕蓋住盤面：找不到盤面', () {
      final Screen s = paint(Board(parse(kSix)));
      s.fill(0, 0, s.width, s.height, const <int>[0, 0, 0], 0.55);
      expect(() => read(s), throwsA(isA<FindBombsReadException>()));
    });

    test('粗線被讀成細線（兩塊併成一塊）會被擋下，不會硬解', () {
      // B 與 D 之間（第 1 行第 4、5 格）那條粗線畫成細線。
      final Board b = Board(parse(kSix))
        ..forceThin = <(int, int, bool)>{(1, 4, true)};
      expect(
        () => read(paint(b)),
        throwsA(
          isA<FindBombsReadException>().having(
            (FindBombsReadException e) => e.failure,
            'failure',
            FindBombsReadFailure.regionMismatch,
          ),
        ),
      );
    });

    test('色塊數剛好對、但分錯了：靠顏色交叉檢查擋下', () {
      // 漏一條粗線（B、D 併成一塊）又多一條（A 拆成兩塊），色塊數仍是 6。
      final Board b = Board(parse(kSix))
        ..forceThin = <(int, int, bool)>{(1, 4, true)};
      final Screen s = paint(b);
      // 在 A 的 (0,0) 與 (0,1) 之間補畫一條粗線。
      final int cx = b.x(1).round(), w = (3 * b.dpr).round();
      s.fill(
        cx - w ~/ 2,
        b.y(0).round(),
        cx - w ~/ 2 + w,
        b.y(1).round(),
        kPit,
      );
      expect(
        () => read(s),
        throwsA(
          isA<FindBombsReadException>().having(
            (FindBombsReadException e) => e.failure,
            'failure',
            FindBombsReadFailure.borderMismatch,
          ),
        ),
      );
    });

    test('畫面上沒有盤面：找不到', () {
      expect(() => read(Screen()), throwsA(isA<FindBombsReadException>()));
    });
  });

  group('限時獎勵', () {
    test('認得出有斜紋的色塊；沒有斜紋就是空的', () {
      for (final int region in <int>[0, 3, 5]) {
        final Board b = Board(parse(kSix))..tape = region;
        final Screen s = paint(b);
        final MeowdokuBoard got = read(s);
        final Set<int> bonus = findBombsBonusRegions(
          s.pixels,
          rowBytes: s.rowBytes,
          board: got,
        );
        // 讀出來的編號跟畫的不一定一樣，用格子比。
        final Set<(int, int)> cells = <(int, int)>{
          for (int r = 0; r < 6; r++)
            for (int c = 0; c < 6; c++)
              if (bonus.contains(got.regions[r][c])) (r, c),
        };
        expect(cells, <(int, int)>{
          for (int r = 0; r < 6; r++)
            for (int c = 0; c < 6; c++)
              if (b.regions[r][c] == region) (r, c),
        });
      }
      final Screen plain = paint(Board(parse(kSix)));
      expect(
        findBombsBonusRegions(
          plain.pixels,
          rowBytes: plain.rowBytes,
          board: read(plain),
        ),
        isEmpty,
      );
    });

    test('廣色域截圖（Display P3、沒轉回 sRGB）的黃色也認得出斜紋', () {
      final Board b = Board(parse(kSix))
        ..tape = 2
        ..tapeYellow = kYellowP3;
      final Screen s = paint(b);
      final MeowdokuBoard got = read(s);
      expect(
        findBombsBonusRegions(s.pixels, rowBytes: s.rowBytes, board: got),
        <int>{got.regions[2][1]},
      );
    });

    test('幫點把限時獎勵那一格排到最後，其餘順序不變', () {
      final MeowdokuBoard board = read(paint(Board(parse(kSix))));
      final int c = board.regions[2][1]; // C
      final List<({int row, int col})> cells = <({int row, int col})>[
        (row: 0, col: 4),
        (row: 2, col: 1),
        (row: 3, col: 5),
        (row: 5, col: 0),
      ];
      expect(orderFindBombsFill(cells, board, <int>{c}), <({int row, int col})>[
        (row: 0, col: 4),
        (row: 3, col: 5),
        (row: 5, col: 0),
        (row: 2, col: 1),
      ]);
      expect(orderFindBombsFill(cells, board, <int>{}), cells);
    });
  });

  group('findBombsItemModeOn', () {
    bool itemMode(void Function(Screen s, Board b) extra, {Board? board}) {
      final Board b = board ?? Board(parse(kSix));
      final Screen s = paint(b);
      extra(s, b);
      return findBombsItemModeOn(
        s.pixels,
        width: s.width,
        height: s.height,
        rowBytes: s.rowBytes,
        board: read(s),
      );
    }

    // 實機量到的版面（dp，從盤面下緣算）：道具鈕 58～113、約 90 寬；16:9 的螢幕上底部
    // 導覽列的「目前分頁」從 121 開始。
    int below(Board b, double dp) => (b.top + b.size + dp * b.dpr).round();

    test('道具鈕亮著（整顆黃）：是', () {
      expect(
        itemMode((Screen s, Board b) {
          s.fill(700, below(b, 58), 940, below(b, 113), kYellow);
        }),
        isTrue,
      );
    });

    test('每條直的粗線都貼著斜紋色塊（只露出一半）：照樣換算得出 dp、認得出亮著的道具鈕', () {
      // A 是獎勵色塊，直的粗線全貼著它；只量直線的話，dp 會估成一半，掃描範圍就到不了
      // 道具鈕。
      final Board b = Board(
        parse(const <String>['ABBB', 'ACCC', 'ADDD', 'ADDD']),
      )..tape = 0;
      expect(
        itemMode((Screen s, Board b) {
          s.fill(700, below(b, 58), 940, below(b, 113), kYellow);
        }, board: b),
        isTrue,
      );
    });

    test('道具鈕亮著、截圖是 Display P3 的數值：是', () {
      expect(
        itemMode((Screen s, Board b) {
          s.fill(700, below(b, 58), 940, below(b, 113), kYellowP3);
        }),
        isTrue,
      );
    });

    test('平常：不是；底部導覽列的黃色分頁不算，16:9 時緊貼在道具列下面也一樣', () {
      expect(itemMode((Screen s, Board b) {}), isFalse);
      expect(
        itemMode((Screen s, Board b) {
          s.fill(40, 2330, 300, 2440, kYellow);
        }),
        isFalse,
      );
      expect(
        itemMode((Screen s, Board b) {
          s.fill(40, below(b, 121), 300, below(b, 165), kYellow);
        }),
        isFalse,
      );
    });
  });

  test('前景是不是找炸彈：正式的套件名和後面多一段的變體都算，只是開頭一樣的不算', () {
    expect(isFindBombsPackage('com.zinnia.games.findbombs'), isTrue);
    expect(isFindBombsPackage('com.zinnia.games.findbombs.test'), isTrue);
    expect(isFindBombsPackage('com.zinnia.games.findbombs.dev'), isTrue);
    expect(isFindBombsPackage('com.zinnia.games.findbombs2'), isFalse);
    expect(isFindBombsPackage('com.zinnia.games'), isFalse);
    expect(isFindBombsPackage('com.android.chrome'), isFalse);
    expect(isFindBombsPackage(''), isFalse);
    expect(
      isFindBombsPackage(null),
      isFalse,
      reason: '問不到前景 App 時照舊當成 MeowDoku',
    );
  });

  test('幫點中途停止的訊息：找炸彈說「挖」，貓咪在哪裡照舊說「放」', () {
    final AppLocalizations zh = lookupAppLocalizations(const Locale('zh'));
    final AppLocalizations en = lookupAppLocalizations(const Locale('en'));
    expect(zh.fillLeftApp(3, 'bombs'), contains('已挖 3 隻'));
    expect(zh.fillLeftApp(3, 'cats'), contains('已放 3 隻'));
    expect(zh.logFillStopped(2, 'bombs'), contains('已挖 2 隻'));
    expect(zh.fillCancelled(1, 'cats'), contains('已放 1 隻'));
    expect(zh.fillNoFront(4, 'bombs'), contains('已挖 4 隻'));
    expect(en.fillLeftApp(3, 'bombs'), contains('3 dug up'));
    expect(en.fillLeftApp(3, 'cats'), contains('3 placed'));
  });

  group('2026-12-03 起的方塊盤面（色塊之間沒有黑線）', () {
    test('讀出 4、5、6、8～12 格：靠相鄰兩格的顏色分色塊', () {
      expectTileReads(TileBoard(parse(kSix)));
      for (final int n in <int>[4, 5, 8, 9, 10, 11, 12]) {
        expectTileReads(TileBoard(strips(n)));
      }
    });

    test('其他螢幕密度（dpr 2、3.5、4）', () {
      expectTileReads(
        TileBoard(strips(9), dpr: 2, left: 30, top: 380, size: 660),
        onto: Screen(width: 720, height: 1600),
      );
      expectTileReads(
        TileBoard(strips(11), dpr: 3.5, left: 55, top: 640, size: 1330),
        onto: Screen(width: 1440, height: 3120),
      );
      expectTileReads(
        TileBoard(parse(kSix), dpr: 4, left: 64, top: 730, size: 1472),
        onto: Screen(width: 1600, height: 3500),
      );
    });

    test('平貼的格子（找到的顏色、挖開的格子）跟凸起的同色格子併在一起；最接近的顏色相鄰也分得開', () {
      // D 是毒、J 是星：十二種裡去掉明暗後最接近的一對（41）；B 太陽和 C 雷在廣色域截圖下最接近（38）。
      final TileBoard b =
          TileBoard(parse(const <String>['DDDJJ', 'DDJJJ', 'AAJJB', 'AACBB', 'ACCCB']))
            ..solved = <int>{3}
            ..dirt = <(int, int)>{(1, 3)}
            ..monsters = <(int, int)>{(0, 1), (3, 0)};
      final MeowdokuBoard got = expectTileReads(b);
      expect(got.cats[0][1] && got.cats[3][0] && !got.cats[1][3], isTrue);
    });

    test('玩到一半：自己的叉、自動的淡叉、雷達的藍叉、土堆、炸彈怪', () {
      final TileBoard b = TileBoard(parse(kSix))
        ..solved = <int>{0}
        ..monsters = <(int, int)>{(0, 0), (4, 1)}
        ..faint = <(int, int)>{(0, 1), (0, 2), (1, 0), (2, 0)}
        ..crosses = <(int, int)>{(0, 4), (3, 3), (5, 5)}
        ..scanned = <(int, int)>{(1, 4), (2, 3), (4, 5)}
        ..dirt = <(int, int)>{(5, 2)};
      final MeowdokuBoard got = expectTileReads(b);
      expect(<(int, int)>{
        for (int r = 0; r < 6; r++)
          for (int c = 0; c < 6; c++)
            if (got.cats[r][c]) (r, c),
      }, b.monsters);
    });

    test('好幾排幾乎每格都打叉、下面幾排又平貼：照樣數得出格數（平均量不到時逐點投票）', () {
      // 第 53 關的色塊排法，照找炸彈 repo 的 v4_l53_crossed：第 0、4、8 排各打九個叉，G、H、J 找到了、平貼。
      // 叉外圍的深色邊在同一排落在同樣的高度，平貼又讓經過它的橫線變淡，平均亮度在格子中間多出的谷超過
      // 典型谷深的一半，被當成真格子更細。只打叉、不平貼的話平均量得出來。
      const List<String> l53 = <String>[
        'EEEAADDDDB', 'EEEACDDDDB', 'EEFFCCDDDD', 'EEEFFFDHHD', 'EEEFFFHHHD',
        'EEEFFFHHHH', 'EIGFFFFHHH', 'EIGGGGFHHH', 'EIIGGJFFHH', 'IIIGGJJJHH',
      ];
      for (final double dpr in <double>[2, 2.625, 3.5]) {
        expectTileReads(
          TileBoard(parse(l53), dpr: dpr)
            ..solved = <int>{6, 7, 9}
            ..crosses = <(int, int)>{
              for (final int r in <int>[0, 4, 8])
                for (int c = 0; c < 9; c++) (r, c),
            },
        );
      }
    });

    test('讀不到顏色的格子：鄰居都是同一塊才併進去；兩格相鄰都讀不到就報錯，不猜', () {
      // 灰色蓋住格子下半部（取顏色的四點都在那裡），亮度跟格子差不多，格線照樣量得到。
      void cover(Screen s, TileBoard b, int r, int c, {double to = 1, List<int> rgb = const <int>[200, 200, 200]}) =>
          s.fill(
            (b.x(c) + b.cell * 0.05).round(),
            (b.y(r) + b.cell * 0.6).round(),
            (b.x(c) + b.cell * to - b.cell * 0.05).round(),
            (b.y(r + 1) - b.cell * 0.05).round(),
            rgb,
          );
      const List<String> layout = <String>['AABB', 'AAAB', 'AABB', 'CCDD'];
      final TileBoard b = TileBoard(parse(layout));

      // 只有一格讀不到，鄰居都是 A：併進 A。
      final Screen one = paintTiles(b);
      cover(one, b, 1, 0);
      expect(canonical(read(one).regions), canonical(b.regions));

      // (1,1) 和 (1,2) 都是 A、都讀不到：只看讀得到的鄰居的話，(1,2) 會併進 B，A 還在，
      // 色塊數照樣是 4，分錯了也不報錯。
      final Screen two = paintTiles(b);
      cover(two, b, 1, 1);
      cover(two, b, 1, 2);
      expect(() => read(two), throwsA(isA<FindBombsReadException>()));

      // 左半邊兩點是別的顏色、右半邊兩點是 A（平手）：算讀不到，不挑先看到的那個；鄰居都是 A，
      // 併進 A。挑先看到的話，這格會變成一個不存在的色塊。
      final TileBoard flat = TileBoard(parse(const <String>['AAAB', 'AAAB', 'CCDB', 'CDDD']));
      final Screen tie = paintTiles(flat);
      cover(tie, flat, 0, 1, to: 0.5, rgb: kTints[3]);
      expect(canonical(read(tie).regions), canonical(flat.regions));
    });

    test('限時獎勵：只認斜紋圍起來的色塊，旁邊共用一段斜紋的不算；貼著盤面邊緣、角落也一樣；被它包住的色塊也不算', () {
      // 後兩個：C 整塊被 B 包住；C 靠著上緣、三面被 B 包住。
      for (final List<String> rows in <List<String>>[
        kSix,
        const <String>['ABBB', 'ACCC', 'ADDD', 'ADDD'],
        const <String>['BBBAA', 'BCBAA', 'BBBDD', 'EEEDD', 'EEEDD'],
        const <String>['BCCBA', 'BCCBA', 'BBBBA', 'DDEEA', 'DDEEA'],
      ]) {
        final int n = rows.length;
        for (int region = 0; region < n; region++) {
          for (final List<int> yellow in <List<int>>[kYellow, kYellowP3]) {
            final TileBoard b = TileBoard(parse(rows))
              ..tape = region
              ..tapeYellow = yellow;
            final Screen s = paintTiles(b);
            final MeowdokuBoard got = read(s);
            final Set<int> bonus = findBombsBonusRegions(s.pixels, rowBytes: s.rowBytes, board: got);
            expect(
              <(int, int)>{
                for (int r = 0; r < n; r++)
                  for (int c = 0; c < n; c++)
                    if (bonus.contains(got.regions[r][c])) (r, c),
              },
              <(int, int)>{
                for (int r = 0; r < n; r++)
                  for (int c = 0; c < n; c++)
                    if (b.regions[r][c] == region) (r, c),
              },
              reason: 'region $region',
            );
          }
        }
      }
      final Screen plain = paintTiles(TileBoard(parse(kSix)));
      expect(findBombsBonusRegions(plain.pixels, rowBytes: plain.rowBytes, board: read(plain)), isEmpty);
    });

    test('道具鈕：dp 從托盤量；亮起時上淺下深的黃（含廣色域截圖）認得出，平常不是', () {
      bool itemMode(TileBoard b, void Function(Screen s) extra, {Screen? onto}) {
        final Screen s = paintTiles(b, onto: onto);
        extra(s);
        return findBombsItemModeOn(
          s.pixels,
          width: s.width,
          height: s.height,
          rowBytes: s.rowBytes,
          board: read(s),
        );
      }

      final TileBoard b = TileBoard(parse(kSix));
      expect(itemMode(b, (Screen s) => b.litButton(s)), isTrue);
      expect(
        itemMode(
          b,
          (Screen s) =>
              b.litButton(s, topColor: kLitTopP3, bottomColor: kYellowP3),
        ),
        isTrue,
      );
      // 掃的範圍是按鈕的上半部；廣色域截圖裡最淡的那段（251,230,122）藍通道過不了斜紋用的
      // 主色黃門檻，整段都是它也要認得出來（實機截圖縮放後有幾張就是這樣）。
      expect(
        itemMode(
          b,
          (Screen s) =>
              b.litButton(s, topColor: kLitTopP3, bottomColor: kLitTopP3),
        ),
        isTrue,
      );
      expect(itemMode(b, (Screen s) {}), isFalse);
      // 密度跟盤面寬度對不上時，掃描範圍跟著托盤量到的 dp 走：dpr 4、盤面 240dp，只靠盤面
      // 寬度猜（約 2.5）的話，掃描範圍會停在按鈕上緣附近。
      final TileBoard dense = TileBoard(
        parse(kSix),
        dpr: 4,
        left: 64,
        top: 730,
        size: 960,
      );
      expect(
        itemMode(
          dense,
          (Screen s) => dense.litButton(s),
          onto: Screen(width: 1600, height: 3500),
        ),
        isTrue,
      );
    });

    test('寬托盤（用手勢返回的手機，14dp）：盤面照讀，道具鈕的掃描範圍跟著往下 14dp', () {
      // 螢幕寬、密度，格子從離邊 30dp 開始：作者的 Sony、360dp 寬的手機、dpr 4 的
      for (final (double wide, double dpr) in <(double, double)>[(1096, 2.625), (1080, 3), (1440, 4)]) {
        for (final List<List<int>> regions in <List<List<int>>>[parse(kSix), strips(10)]) {
          final double left = 30 * dpr;
          final TileBoard b = TileBoard(regions, dpr: dpr, left: left, top: 721, size: wide - 2 * left, tray: 14);
          Screen paint(void Function(Screen s) extra) {
            final Screen s = paintTiles(b, onto: Screen(width: wide.round(), height: 3200));
            extra(s);
            return s;
          }

          bool itemMode(Screen s) => findBombsItemModeOn(
            s.pixels,
            width: s.width,
            height: s.height,
            rowBytes: s.rowBytes,
            board: read(s),
          );

          expectTileReads(b, onto: Screen(width: wide.round(), height: 3200));
          expect(itemMode(paint((Screen s) {})), isFalse);
          // 遊戲裡狀態列固定三行高，道具鈕實際在 76dp
          expect(itemMode(paint((Screen s) => b.litButton(s, from: 76))), isTrue, reason: '$wide／$dpr');
          // 掃描範圍只到 100dp，再下面的黃色不算（矮螢幕的導覽列從 121dp 開始）。密度照 6dp 算的話，
          // Sony 的寬度上會多掃 29dp
          expect(itemMode(paint((Screen s) => b.litButton(s, from: 102))), isFalse, reason: '$wide／$dpr');
          expect(itemMode(paint((Screen s) => b.litButton(s, from: 121))), isFalse, reason: '$wide／$dpr');
          // 上緣也跟著往下：離格子下緣 2～54dp 的黃色在範圍外
          expect(itemMode(paint((Screen s) => b.litButton(s, from: -12))), isFalse, reason: '$wide／$dpr');
        }
      }
    });

    test('窄托盤（6dp）不會被當成寬的：掃描範圍照舊從盤面下方 40dp 開始', () {
      for (final (double wide, double dpr) in <(double, double)>[(1096, 2.625), (1080, 3), (1440, 4)]) {
        final double left = 16 * dpr;
        final TileBoard b = TileBoard(strips(10), dpr: dpr, left: left, top: 721, size: wide - 2 * left);
        final Screen s = paintTiles(b, onto: Screen(width: wide.round(), height: 3200));
        // 只露出 2～54dp 的黃色：當成寬托盤的話從 54dp 才開始掃，就看不到了
        b.litButton(s, from: 2);
        expect(
          findBombsItemModeOn(s.pixels, width: s.width, height: s.height, rowBytes: s.rowBytes, board: read(s)),
          isTrue,
          reason: '$wide／$dpr',
        );
      }
    });
  });
}
