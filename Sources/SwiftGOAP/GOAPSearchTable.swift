/// What a search knows about one state it has reached.
@usableFromInline
struct GOAPSearchNode<State: WorldState> {
    @usableFromInline var state: State
    /// The cost of the cheapest path to the state found so far.
    @usableFromInline var cost: Int
    /// The step that path ends with: the node it was taken from, and the
    /// action taken, as the list of actions that node was offered and the
    /// action's place in it. Not read for the start, which no step leads to.
    @usableFromInline var parent: UInt32
    @usableFromInline var list: UInt32
    @usableFromInline var action: UInt32
    /// Whether the state has been taken off the frontier and expanded, and no
    /// cheaper path to it has turned up since.
    @usableFromInline var isClosed: Bool

    @inlinable
    init(state: State, cost: Int, parent: UInt32, list: UInt32, action: UInt32) {
        self.state = state
        self.cost = cost
        self.parent = parent
        self.list = list
        self.action = action
        self.isClosed = false
    }
}

/// The states one search has reached, each under a number of its own.
///
/// A search asks one thing of every successor it generates: has this state
/// been reached before, and if so, what is known about it. The table answers
/// with the state's number, and everything known sits in `nodes` under that
/// number, so a successor is hashed once and found once. The frontier and the
/// paths back to the start carry numbers too, not states.
///
/// States are numbered in the order they are first reached: the start is 0.
/// Nothing is ever removed.
///
/// The table is open-addressed with linear probing. A slot is empty (zero) or
/// holds a node's number plus one in its low half and 32 bits of the state's
/// hash in its high half; those bits place the entry and turn away nearly
/// every state that is not the one looked for without a look at the state
/// itself. They also mean that growing the table hashes nothing again.
@usableFromInline
struct GOAPSearchTable<State: WorldState> {
    @usableFromInline typealias Node = GOAPSearchNode<State>

    /// The nodes, `count` of them, with room for `capacity`.
    @usableFromInline var nodes: UnsafeMutablePointer<Node>
    @usableFromInline var count: Int
    @usableFromInline var capacity: Int
    /// Twice as many slots as there is room for nodes, so that the table is
    /// never more than half full and a probe stays a slot or two long.
    @usableFromInline var slots: UnsafeMutablePointer<UInt64>
    /// How far right the 32 bits of an entry go to give its first slot.
    @usableFromInline var shift: UInt64

    /// A table holding `start` as node 0. Whoever makes one calls
    /// `deallocate()` when the search is over.
    @inlinable
    init(start: State) {
        capacity = 16
        count = 1
        nodes = .allocate(capacity: 16)
        nodes.initialize(to: Node(state: start, cost: 0, parent: 0, list: 0, action: 0))
        slots = .allocate(capacity: 32)
        slots.initialize(repeating: 0, count: 32)
        shift = 27
        let tag = Self.tag(of: start)
        slots[Int(truncatingIfNeeded: tag >> shift)] = tag << 32 | 1
    }

    /// Lets go of every state held and of the memory. The table is not to be
    /// used afterwards.
    @inlinable
    func deallocate() {
        nodes.deinitialize(count: count)
        nodes.deallocate()
        slots.deallocate()
    }

    /// The 32 bits of `state`'s hash the table goes by.
    ///
    /// The multiplication spreads whatever the hash has over the high half,
    /// which is the half kept, and the highest of those bits choose the slot:
    /// a hash that is only 32 bits wide, or one that varies only in its low
    /// bits, still fills the table evenly.
    @inlinable
    static func tag(of state: State) -> UInt64 {
        (state.searchHash &* 0x9E37_79B9_7F4A_7C15) >> 32
    }

    /// The number of the node that holds `state`, or, when none does, the
    /// slot a new node for it goes in, as `-1 - slot`.
    @inlinable
    func find(_ state: State, tag: UInt64) -> Int {
        let mask = capacity &* 2 &- 1
        var position = Int(truncatingIfNeeded: tag >> shift)
        while true {
            let slot = slots[position]
            if slot == 0 { return -1 - position }
            if slot >> 32 == tag {
                let index = Int(truncatingIfNeeded: slot & 0xFFFF_FFFF) &- 1
                if nodes[index].state == state { return index }
            }
            position = (position &+ 1) & mask
        }
    }

    /// Adds `node` as the newest, in the slot `find` gave for its state.
    @inlinable
    mutating func append(_ node: consuming Node, tag: UInt64, slot: Int) {
        (nodes + count).initialize(to: node)
        count &+= 1
        slots[slot] = tag << 32 | UInt64(truncatingIfNeeded: count)
        if count == capacity { grow() }
    }

    /// Doubles the room. The nodes move as they are; every entry is placed
    /// again by the bits it carries.
    @inlinable
    mutating func grow() {
        // A node's number plus one has to fit the low half of an entry.
        precondition(
            UInt64(truncatingIfNeeded: capacity) < 0x8000_0000,
            "a search cannot hold more than 2 147 483 648 states"
        )
        let room = capacity &* 2
        let moved = UnsafeMutablePointer<Node>.allocate(capacity: room)
        moved.moveInitialize(from: nodes, count: count)
        nodes.deallocate()
        nodes = moved

        let slotCount = room &* 2
        let placed = UnsafeMutablePointer<UInt64>.allocate(capacity: slotCount)
        placed.initialize(repeating: 0, count: slotCount)
        shift &-= 1
        let mask = slotCount &- 1
        for old in 0..<(capacity &* 2) {
            let entry = slots[old]
            if entry == 0 { continue }
            var position = Int(truncatingIfNeeded: (entry >> 32) >> shift)
            while placed[position] != 0 { position = (position &+ 1) & mask }
            placed[position] = entry
        }
        slots.deallocate()
        slots = placed
        capacity = room
    }
}
