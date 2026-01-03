# AI Sleep Screen Generator for KOReader

Generate artistic sleep screen images using Google Gemini based on your current reading context. The plugin creates a custom illustration inspired by the page you are currently reading, optimized for E-ink displays (both B&W and Color).

## Features

- **Context-Aware Generation**: Analyzes page content to create narrative illustrations (characters, settings, mood).
- **Google Gemini Integration**: Uses `gemini-2.5-flash-image` for high-quality image generation.
- **E-ink Optimization**:
  - **Standard**: "Ligne Claire" / Pen & Ink style for high contrast B&W screens.
  - **Color**: Vintage "Sunday Comics" style provided for color e-ink (Kaleido) devices.
- **Seamless Integration**: Automatically sets the generated image as your device's sleep screen.
- **Smart Deduplication**: Prevents regenerating images for the same page/book.

## 🚀 Quick Start

### 1. Get API Key
Get your free API key from [Google AI Studio](https://makersuite.google.com/app/apikey).

### 2. Installation
Copy the `sleepscreenai.koplugin` folder to your device's plugins directory:
```
/koreader/plugins/sleepscreenai.koplugin/
```

### 3. Configuration
1. Open `sleepscreenai.koplugin/main.lua` in a text editor (recommended).
2. Update the `CONFIG` section at the top:
   ```lua
   local CONFIG = {
       -- Paste your API Key here
       API_KEY = "your_api_key_here",
       
       -- Set to true if you have a Color E-ink device
       IS_COLOR_EINK = false, 
       
       -- Default model
       DEFAULT_MODEL = "gemini-2.5-flash-image",
   }
   ```
3. Restart KOReader.

## Usage

### Generate Sleep Screen
1. Open a book to the page you want to visualize.
2. Go to **Tools** → **AI Sleep Screen** → **Generate Sleep Screen Image**.
3. Wait ~15 seconds.
4. Preview the image and tap **Set as Sleep Screen**.

### Alternative Methods
- **Highlight Text**: Select a text passage and tap **Generate Sleep Screen** in the popup menu.
  > *Note: You may need to enable this button in **Settings → Taps & Gestures → Customize highlight menu**.*
- **Gestures**: You can trigger generation with a gesture (e.g. Multi Swipe Up-Down). Configure this in **Settings → Taps & Gestures → Gesture Manager** by assigning the "Generate Sleep Screen Image" action.

### View Gallery
Go to **Tools** → **AI Sleep Screen** → **View Generated Images** to manage your collection.

## Advanced Configuration

You can customize the prompt templates in `main.lua` to change the artistic style. Look for the `PROMPT_TEMPLATES` table in the `CONFIG` section.

## Troubleshooting

- **"Please configure your API key"**: Ensure `API_KEY` is set in `main.lua`.
- **"Could not extract page content"**: Try a page with more text.
- **Images look washed out**: If using a B&W screen, ensure `IS_COLOR_EINK` is `false`.

## License
MIT / KOReader License
