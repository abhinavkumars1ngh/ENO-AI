# Run ENO on your Mac

Eno Server is the menu-bar app that lets a paired phone use a local model.
This beta targets Apple Silicon. Use the [Mac beta download](https://github.com/abhinavkumars1ngh/ENO-AI/releases/tag/mac-beta-1) for the compiled app and Python runtime source in one folder. The binary is locally signed and has no Apple notarization. You can also build it yourself below.

## First launch

1. Extract the ZIP and move the whole folder somewhere writable, such as your home folder. Keep the app alongside the backend. On this Mac, the runtime was tested with native arm64 Python 3.12.
2. Open Terminal in the extracted folder and set up the environment for local **text chat**. This step needs internet access. If you already have a working ENO MLX environment you can select that interpreter instead.

   ```sh
   python3.12 -m venv .venv
   .venv/bin/python -m pip install -r requirements-mac.txt
   echo "$PWD/.venv/bin/python"
   ```

3. Supply a compatible local model. The verified example is [mlx-community/gemma-2-2b-it-4bit](https://huggingface.co/mlx-community/gemma-2-2b-it-4bit), around 1.5 GB, subject to the Gemma terms on its model card. If you have the complete model folder, put it in `mlx_models/gemma-2-2b-it-4bit` under the extracted folder. An existing complete Hugging Face snapshot in the standard user cache also works. Otherwise, after accepting the model terms, download it once from this folder:

   ```sh
   HF_HUB_DOWNLOAD_TIMEOUT=120 HF_HUB_ETAG_TIMEOUT=60 HF_HUB_DISABLE_XET=1 \
     .venv/bin/hf download mlx-community/gemma-2-2b-it-4bit \
     --local-dir mlx_models/gemma-2-2b-it-4bit
   ```

   Repeat the same command to resume an interrupted download. ENO starts its backend with Hugging Face and Transformers in offline mode.

4. Open **Eno Server.app**. For **Repository folder**, enter the full path of the folder containing `backend`. For **MLX Python interpreter**, paste the absolute path printed in step 2. Set **Address shown in QR** to your Mac’s reachable Wi-Fi address and keep the admin and TLS ports distinct. Click **Start backend**.
5. Under **Local models on this Mac**, select the installed model. Click **New QR invitation**. With the phone on the same Wi-Fi, open the ENO phone app’s Local mode and scan the invitation. Ask “What is two plus two?” A first reply may take longer while the Mac loads the model.
6. Use the paw in the menu bar to reopen the window. Keep the Mac awake while using Local mode. **Stop backend** ends the session.

This setup covers text inference. Voice input, spoken replies and photo analysis require their respective local inference packages and compatible models. The mobile app can list only the capabilities available from the configured host.

## Build the app from source

Clone ENO-AI on a Mac with Xcode and Flutter (tested with 3.38.6). In the checkout run:

```sh
cd apps/server_mac
flutter pub get --enforce-lockfile
flutter test
flutter build macos --release
```

Open `build/macos/Build/Products/Release/Eno Server.app`. Use the checkout root for **Repository folder** and follow the same environment and model setup above.
