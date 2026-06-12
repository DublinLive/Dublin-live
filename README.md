# dublin_transport

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Running it locally in the phone:

### 1. Accept Xcode license (one-time)
sudo xcodebuild -license accept

### 2. Get Flutter packages
cd /Users/siddarthpatil/Documents/Projects/Dublin-live
flutter pub get

### 3. Install iOS pods
cd ios
pod install

### 4. Open Xcode and configure signing (do this manually in the UI)
open Runner.xcworkspace

### 5. Confirm device is visible
cd ..
flutter devices

### 5.1. To run it in a emulator
open -a Simulator

### 6. Run on your iPhone
flutter run
