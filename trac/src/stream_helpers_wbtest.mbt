///|
/// Hands out `data` at most `step` bytes per read, so a test decides where
/// every chunk boundary falls; a pipe passes each write to one read without
/// joining it to the next.
fn trickle(data : Bytes, step~ : Int32) -> @io.MemoryReader {
  @io.MemoryReader(w => {
    for at = 0; at < data.length(); at = at + step {
      w.write(data[at:at + step.min(data.length() - at)])
    }
  })
}

///|
/// Collects what is written to it.
struct Collector {
  buffer : Buffer
}

///|
fn Collector::new() -> Collector {
  { buffer: Buffer(), }
}

///|
impl @io.Writer for Collector with fn write_once(self, buf, offset~, len~) {
  self.buffer.write_bytesview(buf[offset:offset + len])
  len
}

///|
/// Bytes that are not text and differ from one position to the next, so a
/// misplaced or dropped chunk shows.
fn sample(size : Int32) -> Bytes {
  Bytes::makei(size, i => (i * 7 + 255).to_byte())
}
