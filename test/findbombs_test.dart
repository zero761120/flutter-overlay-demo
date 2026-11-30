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
}
