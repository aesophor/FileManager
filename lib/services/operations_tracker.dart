import 'package:flutter/widgets.dart';

enum OperationKind { copy, move, compress, extract, upload }

/// One ongoing copy / move / compress / extract (or an edited file being sent
/// back), listed by the operations button in the folder view of each storage
/// it reads or writes.
class OngoingOperation {
  final int id;
  final OperationKind kind;
  final String name; // the item / archive
  final String destination; // where it goes, as shown to the user

  /// Storages it involves (FileManagerProvider.storageKeyFor): the button of
  /// each one lists it. Worked out when asked: the volumes and picked folders
  /// can change while it runs, and the folder view's key follows them.
  final Set<String> Function() _storages;
  Set<String> get storages => _storages();

  /// False while it waits its turn (an earlier item / archive job).
  final ValueNotifier<bool> started = ValueNotifier(false);

  /// 0..1; null while unknown.
  final ValueNotifier<double?> progress = ValueNotifier(null);

  /// Brings back its full-screen progress dialog (it was hidden); null when it
  /// has none. [canOpen] says whether that's possible right now.
  final bool Function()? canOpen;
  final void Function(BuildContext context)? open;

  OngoingOperation._({
    required this.id,
    required this.kind,
    required this.name,
    required this.destination,
    required Set<String> Function() storages,
    this.canOpen,
    this.open,
  }) : _storages = storages;
}

/// Every ongoing operation, for the operations button. Whoever runs one adds
/// it ([add]) and takes it off when it's over ([remove]), right away.
class OperationsTracker {
  OperationsTracker._();
  static final OperationsTracker instance = OperationsTracker._();

  final ValueNotifier<List<OngoingOperation>> operations = ValueNotifier(const []);
  int _ids = 0;

  OngoingOperation add({
    required OperationKind kind,
    required String name,
    required String destination,
    required Set<String> Function() storages,
    bool started = false,
    bool Function()? canOpen,
    void Function(BuildContext context)? open,
  }) {
    final op = OngoingOperation._(
      id: ++_ids,
      kind: kind,
      name: name,
      destination: destination,
      storages: storages,
      canOpen: canOpen,
      open: open,
    )..started.value = started;
    operations.value = [...operations.value, op];
    return op;
  }

  void remove(OngoingOperation? op) {
    if (op == null) return;
    removeAll([op]);
  }

  void removeAll(Iterable<OngoingOperation> ops) {
    final ids = ops.map((o) => o.id).toSet();
    if (ids.isEmpty) return;
    final left = operations.value.where((o) => !ids.contains(o.id)).toList();
    if (left.length != operations.value.length) operations.value = left;
  }

  /// The ones that involve storage [key].
  List<OngoingOperation> forStorage(List<OngoingOperation> all, String key) =>
      all.where((o) => o.storages.contains(key)).toList();
}
