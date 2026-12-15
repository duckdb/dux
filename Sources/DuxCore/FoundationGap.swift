// One function the toolchain leaves out. The terminal emulation copies a line of cells with
// `UnsafeMutableBufferPointer.initialize(fromContentsOf:)` for a slice of a buffer; with Foundation imported,
// the compiler (Swift 6.4 for Windows) takes the copy of that function in Foundation's collections, which
// Foundation's library for Windows does not export, and the program does not link. It is defined here, under
// the name the linker asks for: the same arguments in the same order (the slice, the buffer it is called on),
// the same result (the index after the last element that was set).
#if os(Windows)
@_silgen_name("$sSr22_FoundationCollectionsE10initialize14fromContentsOfSis5SliceVySryxGG_tF")
public func initializeFromContentsOfSlice<Element>(_ source: Slice<UnsafeMutableBufferPointer<Element>>, _ target: UnsafeMutableBufferPointer<Element>) -> Int {
    let count = source.count
    guard count > 0 else { return target.startIndex }
    precondition(count <= target.count, "the buffer is too small for what is copied into it")
    guard let from = source.base.baseAddress, let to = target.baseAddress else { return target.startIndex }
    to.initialize(from: from + source.startIndex, count: count)
    return target.startIndex + count
}
#endif
