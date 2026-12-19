# DuplicatePhotoFinder

DuplicatePhotoFinder groups similar shots in Apple Photos so you can pick your
favorites without searching through your library. It learns from your Keep and
Drop decisions on your Mac and suggests which photos to keep next.

- **Compare details.** Press **Z** to line up two shots. Zoom in on both and hold **Tab** to switch between them. Drag a divider or blend the images to spot movement.
- **Keep several.** Press **K** to keep one photo or **D** to drop it. Both keys leave the other photos alone.
- **Review locally.** Your Mac analyzes the photos and saves your decisions. Photos may download images from iCloud during the scan.

> **Drop never deletes a photo.** DuplicatePhotoFinder records your choices in its own database and leaves your Photos library unchanged.

## Download for Mac

You need an Apple silicon Mac with macOS 15 or later.

1. Open the [latest release](https://github.com/stepankuzmin/DuplicatePhotoFinder.app/releases/latest) and download the ZIP ending in `-macOS-arm64.zip` under **Assets**.
2. Unzip the file and move `DuplicatePhotoFinder.app` to **Applications**.
3. Open the app and allow access to Photos. The first scan includes bursts and skips screenshots and hidden photos.

Apple hasn’t notarized the app. If macOS blocks it, see [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445).

For versions after v0.1.0, open [Releases](https://github.com/stepankuzmin/DuplicatePhotoFinder.app/releases) to see what changed and follow links to individual commits.

## Pick two shots from a row of four

1. Select photo 2 and press **Space**. The app marks it Keep and the rest of the row Drop.
2. Select photo 4 and press **K** to keep it too.
3. Press **Return** to accept the decisions for the entire series and move to the next one.

You now have **Keep** on photos 2 and 4 and **Drop** on photos 1 and 3.

Press **Command+Z** to undo the last action or **?** to see all shortcuts.

## Build from source

1. If you need the Xcode Command Line Tools, install them and wait for the installer to finish.

   ```sh
   xcode-select --install
   ```

2. Clone the repository.

   ```sh
   git clone https://github.com/stepankuzmin/DuplicatePhotoFinder.app.git DuplicatePhotoFinder
   ```

3. Change to the project directory.

   ```sh
   cd DuplicatePhotoFinder
   ```

4. Build the app.

   ```sh
   make
   ```

5. Launch DuplicatePhotoFinder.

   ```sh
   open build/DuplicatePhotoFinder.app
   ```
