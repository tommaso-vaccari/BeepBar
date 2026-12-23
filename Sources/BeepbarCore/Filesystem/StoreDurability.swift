/// Whether a store waits for its writes to reach the disk.
///
/// `package`, injected at construction and `durable` in every public initializer: no setting,
/// environment variable or C ABI entry selects `unflushed`, so a shipped build cannot reach it.
/// It exists for test suites that build hundreds of stores at once: on the Windows runners each
/// flush takes milliseconds of a cooperative-pool thread, and together they starve the pool.
/// A process crash keeps unflushed writes; only a machine going down loses them.
package enum StoreDurability: Sendable {
    case durable
    case unflushed
}
