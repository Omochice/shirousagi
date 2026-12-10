///|
/// The Trac operations behind `trac_attachments`.
pub(open) trait AttachmentPort {
  async fn attachments(Self, target : @attachments.Target) -> Array[Json] raise @trac.TracError
  /// Writes the content into `sink`, refusing more than `max_size` bytes; whatever `sink` raises passes through unchanged.
  async fn get_attachment(
    Self,
    target : @attachments.Target,
    filename : String,
    sink : &@io.Writer,
    max_size : Int64,
  ) -> @trac.Received
  /// Sends the `size` bytes `content` yields; whatever `content` raises passes through unchanged.
  async fn put_attachment(
    Self,
    target : @attachments.Target,
    filename : String,
    content : &@io.Reader,
    size : Int64,
    description? : String,
    replace? : Bool,
  ) -> String
  async fn delete_attachment(
    Self,
    target : @attachments.Target,
    filename : String,
  ) -> Unit raise @trac.TracError
}

///|
pub impl AttachmentPort for @trac.Trac with fn attachments(self, target) {
  self |> @attachments.list(target)
}

///|
pub impl AttachmentPort for @trac.Trac with fn get_attachment(
  self,
  target,
  filename,
  sink,
  max_size,
) {
  self |> @attachments.get(target, filename, sink, max_size~)
}

///|
pub impl AttachmentPort for @trac.Trac with fn put_attachment(
  self,
  target,
  filename,
  content,
  size,
  description?,
  replace?,
) {
  self
  |> @attachments.put(target, filename, content, size, description?, replace?)
}

///|
pub impl AttachmentPort for @trac.Trac with fn delete_attachment(
  self,
  target,
  filename,
) {
  self |> @attachments.delete(target, filename)
}
