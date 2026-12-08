///|
/// A failure of the local filesystem, carrying the message shown to the model.
pub suberror FileError {
  FileError(message~ : String)
}

///|
/// The local filesystem access `trac_attachments` depends on.
/// Content passes as whole `Bytes` because the Trac SDK sends and receives an
/// attachment in one piece.
/// A refusal of the filesystem is raised as `FileError`, and any other error,
/// cancellation included, passes through unchanged.
pub(open) trait FilePort {
  /// Writes `content` to a new file at `path` and returns the absolute path written.
  /// An existing file is never replaced.
  async fn save(Self, path : String, content : Bytes) -> String
  /// Reads the regular file at `path`, refusing one longer than `max_size` bytes.
  async fn load(Self, path : String, max_size : Int64) -> Bytes
}
