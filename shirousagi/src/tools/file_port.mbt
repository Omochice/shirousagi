///|
/// A failure of the local filesystem, carrying the message shown to the model.
pub suberror FileError {
  FileError(message~ : String)
}

///|
/// A local file opened for reading.
/// `close` releases the file whether or not the reader was drained.
pub(all) struct LocalContent {
  size : Int64
  reader : &@io.Reader
  close : () -> Unit
}

///|
/// The local filesystem access `trac_attachments` depends on.
/// A refusal of the filesystem, the reads of an opened file included, is
/// raised as `FileError`, and any other error, cancellation included, passes
/// through unchanged.
pub(open) trait FilePort {
  /// Creates a new file at `path`, lets `fill` write its content, and returns the absolute path written.
  /// An existing file is never replaced, and the file is removed when `fill` fails or is cancelled.
  async fn save(Self, path : String, fill : async (&@io.Writer) -> Unit) -> String
  /// Opens the regular file at `path` for reading.
  async fn open(Self, path : String) -> LocalContent
}
