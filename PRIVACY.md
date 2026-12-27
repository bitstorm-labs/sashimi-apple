# Privacy Policy for Sashimi

**Last updated: October 2026**

## Overview

Sashimi is a client for Jellyfin media servers, available for Apple TV, iPhone, iPad and Mac. This privacy policy explains how Sashimi handles your data.

## Data Collection

**Sashimi does not collect, store, or transmit any personal data to us or any third parties.**

### What Sashimi Stores Locally

Sashimi stores the following data locally on your device:

1. **Server Connection Details**
   - Your Jellyfin server URL
   - Authentication tokens (stored securely in iOS Keychain)

2. **User Preferences**
   - Home screen customization settings
   - Video quality preferences

3. **Playback State**
   - Current playback position (synced with your Jellyfin server)

4. **Downloaded Media (iPhone, iPad and Mac)**
   - Movies and episodes you explicitly choose to download, stored in the app's
     private container so they can be played without a network connection
   - Subtitle files accompanying those downloads
   - A local database recording what is downloaded and how far you have watched
   - Downloads never leave your device, and deleting the app removes all of them

5. **Search Index (iPhone, iPad and Mac)**
   - Titles from your server can be added to the system Spotlight index so Siri,
     Shortcuts and Spotlight can find them. The index stays on your device.

### Data Transmission

Sashimi only communicates with:

1. **Your Jellyfin Server** - All media browsing, streaming, and playback progress is sent directly to your own Jellyfin server. This communication is between your device and your server only.

2. **Picture providers, for administrators** - In Edit Artwork, the pictures on offer load straight from the providers your Jellyfin server uses, such as The Movie Database.

3. **No Third-Party Services** - Sashimi does not use any analytics, tracking, crash reporting, or advertising services.

## Data Storage Security

- Authentication tokens are stored in the iOS Keychain using industry-standard encryption
- No sensitive data is stored in plain text
- Data is stored only on your device and your Jellyfin server

## Your Jellyfin Server

Your Jellyfin server has its own privacy practices. Sashimi does not control what data your Jellyfin server collects or stores. Please refer to the Jellyfin documentation and your server administrator for information about server-side data handling.

## Children's Privacy

Sashimi does not knowingly collect any information from children. The app requires access to a Jellyfin server, which is typically set up by adults.

## Changes to This Policy

We may update this privacy policy from time to time. Any changes will be posted to this page and the app's App Store listing.

## Contact

If you have questions about this privacy policy, please open an issue on our GitHub repository:

https://github.com/bitstorm-labs/sashimi-apple/issues

## Open Source

Sashimi is open source software. You can review the complete source code to verify our privacy practices:

https://github.com/bitstorm-labs/sashimi-apple
