//! Ordered provenance of a five-state cell. The replica integer is the
//! big-endian interpretation of the opaque 16-byte Document replica ID.
pub fn Alternative(comptime Kind: type, comptime Value: type) type {
    return struct {
        counter: u64,
        replica: u128,
        ordinal: u16 = 0,
        value: union(enum) { null, type_error: Kind, value: Value },

        const Self = @This();
        pub fn validIdentity(self: Self) bool {
            // Compacted Document assignments can use a zero replica at a
            // positive checkpoint rank. The all-zero root is never a value.
            return self.counter != 0 and (self.replica != 0 or self.ordinal == 0);
        }
        pub fn before(self: Self, other: Self) bool {
            if (self.counter != other.counter) return self.counter < other.counter;
            if (self.replica != other.replica) return self.replica < other.replica;
            return self.ordinal < other.ordinal;
        }
    };
}
