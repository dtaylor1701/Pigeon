/// URL scheme for HTTP requests.
public enum HTTPScheme: String, Sendable {
  /// Unencrypted `http` scheme.
  case http
  /// Encrypted `https` scheme.
  case https
}
