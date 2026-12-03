import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/remote/sftp_client.dart';

const gb = 1000 * 1000 * 1000;

void main() {
  final combine = SftpRemoteClient.combineSpace;

  test('Synology: "/" is the system partition, the Btrfs shares one data volume', () {
    const system = SftpVolume(id: 1, total: 8400 * 1000 * 1000, free: 6500 * 1000 * 1000);
    // Each share is its own Btrfs subvolume: own id, same totals
    final shares = [
      for (var i = 0; i < 5; i++) SftpVolume(id: 100 + i, total: 2200 * gb, free: 2200 * gb - 33 * gb ~/ 10),
    ];
    final s = combine(system, shares)!;
    expect(s.total, 2200 * gb);
    expect(s.used, 33 * gb ~/ 10);
  });

  test('Linux: root disk plus a separate /home disk, each once', () {
    const rootFs = SftpVolume(id: 1, total: 50 * gb, free: 20 * gb);
    const home = SftpVolume(id: 2, total: 1000 * gb, free: 400 * gb);
    final s = combine(rootFs, [rootFs, rootFs, home, rootFs])!;
    expect(s.total, 1050 * gb);
    expect(s.free, 420 * gb);
  });

  test('read-only filesystems (snaps, ISOs) are left out', () {
    const rootFs = SftpVolume(id: 1, total: 50 * gb, free: 20 * gb);
    const snap = SftpVolume(id: 9, total: 1 * gb, free: 0, readOnly: true);
    final s = combine(rootFs, [rootFs, snap])!;
    expect(s.total, 50 * gb);
  });

  test('nothing measurable inside: the start folder alone (old behaviour)', () {
    const home = SftpVolume(id: 3, total: 100 * gb, free: 30 * gb);
    expect(combine(home, const [])!.total, 100 * gb);
    expect(combine(null, const []), isNull);
  });

  test('free space moving a little between calls is still one disk', () {
    final s = combine(null, const [
      SftpVolume(id: 5, total: 4000 * gb, free: 1000 * gb),
      SftpVolume(id: 6, total: 4000 * gb, free: 1000 * gb + 50 * 1000 * 1000),
    ])!;
    expect(s.total, 4000 * gb);
  });

  test('two separate disks of the same size are both counted', () {
    final s = combine(null, const [
      SftpVolume(id: 5, total: 4000 * gb, free: 1000 * gb),
      SftpVolume(id: 6, total: 4000 * gb, free: 2500 * gb),
    ])!;
    expect(s.total, 8000 * gb);
    expect(s.free, 3500 * gb);
  });

  test('no filesystem id (0): matched by size only', () {
    final s = combine(null, const [
      SftpVolume(id: 0, total: 10 * gb, free: 5 * gb),
      SftpVolume(id: 0, total: 10 * gb, free: 5 * gb),
    ])!;
    expect(s.total, 10 * gb);
  });
}
