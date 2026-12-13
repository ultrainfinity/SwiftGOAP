/// A simple binary min-heap priority queue.
///
/// `enqueue` is O(log n), `dequeue` is O(log n), `peek` is O(1). Stable order
/// is not preserved between elements with equal priority.
public struct PriorityQueue<Element> {
    @usableFromInline var heap: [(priority: Int, element: Element)]

    @inlinable
    public init() { heap = [] }
}

extension PriorityQueue: Sendable where Element: Sendable {}

extension PriorityQueue {

    @inlinable public var isEmpty: Bool { heap.isEmpty }
    @inlinable public var count: Int { heap.count }

    @inlinable
    public mutating func enqueue(_ element: Element, priority: Int) {
        heap.append((priority, element))
        siftUp(from: heap.count - 1)
    }

    @inlinable
    public mutating func dequeue() -> Element? {
        guard !heap.isEmpty else { return nil }
        heap.swapAt(0, heap.count - 1)
        let last = heap.removeLast()
        if !heap.isEmpty {
            siftDown(from: 0)
        }
        return last.element
    }

    @inlinable
    public func peek() -> Element? {
        heap.first?.element
    }

    @inlinable
    mutating func siftUp(from index: Int) {
        var i = index
        while i > 0 {
            let parent = (i - 1) / 2
            if heap[i].priority < heap[parent].priority {
                heap.swapAt(i, parent)
                i = parent
            } else {
                return
            }
        }
    }

    @inlinable
    mutating func siftDown(from index: Int) {
        var i = index
        let n = heap.count
        while true {
            let left = 2 * i + 1
            let right = 2 * i + 2
            var smallest = i
            if left < n, heap[left].priority < heap[smallest].priority {
                smallest = left
            }
            if right < n, heap[right].priority < heap[smallest].priority {
                smallest = right
            }
            if smallest == i { return }
            heap.swapAt(i, smallest)
            i = smallest
        }
    }
}
