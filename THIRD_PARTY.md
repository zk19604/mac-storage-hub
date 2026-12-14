# Third-party credits

StorageHub has no third-party code dependencies. It uses only Apple frameworks (SwiftUI, Swift Charts, Security, CryptoKit, IOKit).

## Ideas and references
- **Stats** by Serhiy Mytrovtsiy (github.com/exelban/stats, MIT License). The sensor helper's approach — reading Apple Silicon temperatures through `IOHIDEventSystemClient` with the `0xFF00/5` usage page, and fans through the `AppleSMC` user client — follows the techniques Stats documents in its open source. No code was copied; the helper was written independently and is much smaller.
- **Objective-See** tools (KnockKnock, BlockBlock) inspired the persistence-baseline idea. No code used. docs/SECURITY_CHECKS.md recommends them for real protection.
