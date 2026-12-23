/// Free space an iPhone should have before an update that keeps its data.
abstract final class UpdateStorage {
  /// 18 GB, in the decimal bytes iPhone storage is labeled with.
  static const minFreeBytes = 18 * 1000 * 1000 * 1000;

  /// `true` when [freeBytes] is known and at least [minFreeBytes].
  static bool enough(int? freeBytes) =>
      freeBytes != null && freeBytes >= minFreeBytes;
}
