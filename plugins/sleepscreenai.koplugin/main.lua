local Device = require("device")
local logger = require("logger")
local Event = require("ui/event")
local InputContainer = require("ui/widget/container/inputcontainer")
local NetworkMgr = require("ui/network/manager")
local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Font = require("ui/font")
local Trapper = require("ui/trapper")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local ConfirmBox = require("ui/widget/confirmbox")
local T = require("ffi/util").template
local InputDialog = require("ui/widget/inputdialog")
local _ = require("gettext")

-- ========== PLUGIN CONFIGURATION ==========
-- You can configure these values directly here instead of using the UI settings
local CONFIG = {
    -- Gemini API Key - Get yours from: https://makersuite.google.com/app/apikey
    -- Set your API key here or use the UI settings
    -- If set here, it will be used as fallback when settings don't have an API key
    API_KEY = "",  -- Set to "your-api-key-here" or keep nil to use UI settings
    
    DEFAULT_MODEL = "gemini-2.5-flash-image",
    
    -- Default filename pattern (can be overridden in settings)
    -- Available variables: {title}, {author}, {page}, {progress}, {timestamp}
    DEFAULT_FILENAME_PATTERN = "{title}_{page}.txt",
    
    -- Set to true if you have a Kaleido/color e-ink device (e.g. Kobo Libra Colour)
    IS_COLOR_EINK = false,
    
    PROMPT_TEMPLATES = {
        BW = [[Create a distinct, narrative illustration inspired by the following text from a book. The goal is to create a sleep screen that reminds the reader of where they are in the story.
==========

%s

==========

VISUAL GOAL:
A clear, representational scene that captures the mood, setting, or action described in the text. Do NOT create abstract patterns. Visualize the concrete imagery.

STYLE & TECHNIQUE (Optimized for E-Ink):
1. Style: "Ligne Claire" (clear line), Pen and Ink, or Woodcut. Think vintage book illustrations or high-quality graphic novels.
2. Contrast: HIGH CONTRAST is essential. Bold blacks and clean whites. Avoid subtle grays that get muddy on e-ink.
3. Clarity: Strong silhouettes and defined edges.
4. Composition: Minimalist but narrative. Focus on one or two key elements (a character, an object, a landscape) mentioned in the text.

STRICT RULES:
1. NO TEXT, LETTERS, OR WORDS in the image.
2. NO abstract nonsense. Meaningful imagery only.
3. If the text is dialogue, depict the speakers or the setting.
4. If the text is descriptive, depict the object or place described.

Technical Constraints:
- Use bold lines and clear shading (hatching/stippling).
- Avoid blurry effects, bokeh, or gradients.
- Background: Can be solid black or solid white, but must be clean to support the foreground subject.]],

        COLOR = [[Create a distinct, narrative illustration inspired by the following text from a book. The goal is to create a sleep screen that reminds the reader of where they are in the story.
==========

%s

==========

VISUAL GOAL:
A clear, representational scene that captures the mood, setting, or action described in the text. Do NOT create abstract patterns. Visualize the concrete imagery.

STYLE & TECHNIQUE (Optimized for Kaleido Color E-Ink):
1. Style: "Ligne Claire" (clear line) or "Watercolor with Ink Outlines". Think European comic book art (e.g., Hergé, Moebius).
2. Color Palette: Use a DESATURATED, vintage color palette. Think "Sunday comics" or old book illustrations. Avoid neon or hyper-saturated colors as they don't reproduce well on e-ink.
3. Contrast: Maintain strong black outlines to define shapes. Color should fill these shapes.
4. Clarity: Strong silhouettes and defined edges.
5. Composition: Minimalist but narrative. Focus on one or two key elements (a character, an object, a landscape) mentioned in the text.

STRICT RULES:
1. NO TEXT, LETTERS, OR WORDS in the image.
2. NO abstract nonsense. Meaningful imagery only.
3. If the text is dialogue, depict the speakers or the setting.
4. If the text is descriptive, depict the object or place described.

Technical Constraints:
- Use clear, flat colors or simple watercolor washes.
- Avoid low-contrast color combinations.
- Background: Can be solid (white/black/cream) or simple scenic background to support the foreground subject.]]
    }
}
-- ==========================================

local SleepScreenAI = InputContainer:new {
    name = "sleepscreenai",
    is_doc_only = false,
    settings_file = DataStorage:getSettingsDir() .. "/sleepscreenai.lua",
    settings = nil,
    images_dir = DataStorage:getDataDir() .. "/sleepscreen_images",
}

function SleepScreenAI:init()
    local success, err = pcall(function()
        self.settings = LuaSettings:open(self.settings_file)
        
        -- Create images directory if it doesn't exist
        local lfs = require("libs/libkoreader-lfs")
        local ok, mkdir_err = pcall(function() lfs.mkdir(self.images_dir) end)
        if not ok then
            logger.warn("SleepScreenAI: Failed to create images directory:", mkdir_err)
        end
        
        -- Patch screensaver to support AI generated images
        self:patchScreensaver()
        
        -- Register actions with dispatcher
        self:onDispatcherRegisterActions()
        
        -- Register menu to main menu
        self.ui.menu:registerToMainMenu(self)
        
        -- Add to highlight menu (reader only)
        if self.ui.document then
            self.ui.highlight:addToHighlightDialog("sleepscreen_ai_generate", function(_reader_highlight_instance)
                return {
                    text = _("Generate Sleep Screen"),
                    enabled = Device:hasClipboard(),
                    callback = function()
                        if not CONFIG.API_KEY or CONFIG.API_KEY == "" then
                            UIManager:show(InfoMessage:new{
                                text = _("Please configure your API key in the CONFIG section of main.lua")
                            })
                            return
                        end
                        
                        NetworkMgr:runWhenOnline(function()
                            Trapper:wrap(function()
                                self:generateFromHighlightedText(_reader_highlight_instance.selected_text.text)
                            end)
                        end)
                    end,
                    hold_callback = function()
                        UIManager:show(InfoMessage:new{
                            text = _("Generate a sleep screen image based on the highlighted text using Google Gemini")
                        })
                    end,
                }
            end)
        end
    end)
    
    if not success then
        logger.err("SleepScreenAI: Initialization failed:", err)
        -- Don't crash, just log the error
    end
end

function SleepScreenAI:patchScreensaver()
    local success, err = pcall(function()
        local Screensaver = require("ui/screensaver")
        local ScreenSaverWidget = require("ui/widget/screensaverwidget")
        local ImageWidget = require("ui/widget/imagewidget")
        
        if Screensaver._ai_patched then
            return
        end
        
        if not Screensaver._original_show then
            Screensaver._original_show = Screensaver.show
        end
        
        function Screensaver:show()
            if self.screensaver_type ~= "ai_generated" then
                return Screensaver._original_show(self)
            end
            
            if self.screensaver_widget then
                UIManager:close(self.screensaver_widget)
                self.screensaver_widget = nil
            end
            
            Device.screen_saver_mode = true
            
            local images_dir = DataStorage:getDataDir() .. "/sleepscreen_images"
            local lfs = require("libs/libkoreader-lfs")
            local latest_image = nil
            local latest_time = 0
            
            for file in lfs.dir(images_dir) do
                if file:match("%.jpeg$") then
                    local filepath = images_dir .. "/" .. file
                    if filepath:sub(1, 2) == "./" then
                        filepath = lfs.currentdir() .. "/" .. filepath:sub(3)
                    end
                    
                    local attr = lfs.attributes(filepath)
                    if attr and attr.modification > latest_time then
                        latest_time = attr.modification
                        latest_image = filepath
                    end
                end
            end
            
            if latest_image then
                local Screen = Device.screen
                local Blitbuffer = require("ffi/blitbuffer")
                
                local image_widget = ImageWidget:new{
                    file = latest_image,
                    width = Screen:getWidth(),
                    height = Screen:getHeight(),
                    alpha = true,
                }
                
                self.screensaver_widget = ScreenSaverWidget:new{
                    widget = image_widget,
                    background = Blitbuffer.COLOR_WHITE,
                    covers_fullscreen = true,
                }
                self.screensaver_widget.modal = true
                self.screensaver_widget.dithered = true
                
                UIManager:show(self.screensaver_widget, "full")
            else
                return Screensaver._original_show(self)
            end
        end
        
        Screensaver._ai_patched = true
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to patch screensaver:", err)
    end
end

function SleepScreenAI:onDispatcherRegisterActions()
    local success, err = pcall(function()
        Dispatcher:registerAction("generate_sleep_image", {
            category = "none",
            event = "GenerateSleepImage",
            title = _("Generate Sleep Screen Image"),
            general = true,
            separator = true,
        })
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to register dispatcher actions:", err)
    end
end

function SleepScreenAI:addToMainMenu(menu_items)
    local success, err = pcall(function()
        if self.ui.document then
            -- Reader menu
            menu_items.sleepscreenai = {
                text = _("AI Sleep Screen"),
                sorting_hint = "tools",
                sub_item_table = {
                    {
                        text = _("Generate Sleep Screen Image"),
                        callback = function()
                            self:onGenerateSleepImage()
                        end,
                        hold_callback = function()
                            UIManager:show(InfoMessage:new{
                                text = _("Generate a sleep screen image based on current page content using Google Gemini")
                            })
                        end
                    },
                    {
                        text = _("View Generated Images"),
                        callback = function()
                            self:viewGeneratedImages()
                        end,
                        hold_callback = function()
                            UIManager:show(InfoMessage:new{
                                text = _("Browse previously generated sleep screen images")
                            })
                        end
                    },
                    {
                        text = _("Configure API Settings"),
                        callback = function()
                            self:showAPISettings()
                        end,
                        hold_callback = function()
                            UIManager:show(InfoMessage:new{
                                text = _("Configure Google Gemini API key and model")
                            })
                        end
                    },
                    {
                        text = _("Images Directory"),
                        callback = function()
                            UIManager:show(InfoMessage:new{
                                text = T(_("Images are stored in:\n%1"), self.images_dir)
                            })
                        end
                    }
                }
            }
        else
            -- File manager menu
            menu_items.sleepscreenai = {
                text = _("AI Sleep Screen"),
                sorting_hint = "tools",
                sub_item_table = {
                    {
                        text = _("View Generated Images"),
                        callback = function()
                            self:viewGeneratedImages()
                        end
                    },
                    {
                        text = _("Configure API Settings"),
                        callback = function()
                            self:showAPISettings()
                        end
                    },
                    {
                        text = _("Images Directory"),
                        callback = function()
                            UIManager:show(InfoMessage:new{
                                text = T(_("Images are stored in:\n%1"), self.images_dir)
                            })
                        end
                    }
                }
            }
        end
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to add to main menu:", err)
    end
end

function SleepScreenAI:showAPISettings()
    local success, err = pcall(function()
        local api_key = CONFIG.API_KEY or ""
        
        local input_dialog
        input_dialog = InputDialog:new{
            title = _("API Settings (Read-Only - Edit main.lua)"),
            input = api_key,
            input_hint = _("Enter your Gemini API key"),
            buttons = {
                {
                    {
                        text = _("Cancel"),
                        callback = function()
                            UIManager:close(input_dialog)
                        end,
                    },
                    {
                        text = _("Save"),
                        is_enter_default = true,
                        callback = function()
                            local save_success, save_err = pcall(function()
                                local new_api_key = input_dialog:getInputText()
                                if new_api_key and new_api_key ~= "" then
                                    self.settings:saveSetting("gemini_api_key", new_api_key)
                                    self.settings:flush()
                                    UIManager:show(InfoMessage:new{
                                        text = _("API key saved successfully")
                                    })
                                end
                                UIManager:close(input_dialog)
                                
                                -- Now ask for model
                                self:showModelSettings()
                            end)
                            if not save_success then
                                logger.err("SleepScreenAI: Failed to save API key:", save_err)
                                UIManager:show(InfoMessage:new{
                                    text = _("Failed to save API key. Please try again.")
                                })
                            end
                        end,
                    },
                }
            },
        }
        UIManager:show(input_dialog)
        input_dialog:onShowKeyboard()
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to show API settings:", err)
        UIManager:show(InfoMessage:new{
            text = _("Failed to open API settings. Please check the logs.")
        })
    end
end

function SleepScreenAI:showModelSettings()
    local success, err = pcall(function()
        local model = CONFIG.DEFAULT_MODEL
        
        local input_dialog
        input_dialog = InputDialog:new{
            title = _("Gemini Model for Image Generation (Read-Only)"),
            input = model,
            input_hint = _("e.g., gemini-2.0-flash-exp"),
            buttons = {
                {
                    {
                        text = _("Cancel"),
                        callback = function()
                            UIManager:close(input_dialog)
                        end,
                    },
                    {
                        text = _("Save"),
                        is_enter_default = true,
                        callback = function()
                            local save_success, save_err = pcall(function()
                                local new_model = input_dialog:getInputText()
                                if new_model and new_model ~= "" then
                                    self.settings:saveSetting("gemini_model", new_model)
                                    self.settings:flush()
                                    UIManager:show(InfoMessage:new{
                                        text = _("Model saved successfully")
                                    })
                                end
                                UIManager:close(input_dialog)
                            end)
                            if not save_success then
                                logger.err("SleepScreenAI: Failed to save model:", save_err)
                                UIManager:show(InfoMessage:new{
                                    text = _("Failed to save model. Please try again.")
                                })
                            end
                        end,
                    },
                }
            },
        }
        UIManager:show(input_dialog)
        input_dialog:onShowKeyboard()
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to show model settings:", err)
    end
end

function SleepScreenAI:getBookMetadata()
    local success, result = pcall(function()
        if not self.ui.document then
            logger.warn("SleepScreenAI: No document open")
            return nil
        end
        
        local DocSettings = require("docsettings")
        local doc_settings = DocSettings:open(self.ui.document.file)
        local doc_props = doc_settings:child("doc_props")
        
        return {
            title = doc_props:readSetting("title") or self.ui.document:getProps().title or "Unknown Title",
            authors = doc_props:readSetting("authors") or self.ui.document:getProps().authors or "Unknown Author",
            series = doc_props:readSetting("series") or "",
            language = doc_props:readSetting("language") or "",
            description = doc_props:readSetting("description") or "",
            percent_finished = doc_settings:readSetting("percent_finished") or 0,
            current_page = self.ui.document:getCurrentPage() or 0,
        }
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to get book metadata:", result)
        return nil
    end
    
    return result
end

function SleepScreenAI:getCurrentPageContent()
    local success, result = pcall(function()
        if not self.ui.document then
            return nil
        end
    
        local current_page = self.ui.document:getCurrentPage(true)
        local page_text = ""
        
        local method1_success, selected_text = pcall(function()
            local pos0, pos1
            
            if self.ui.rolling then
                pos0 = self.ui.view:screenToPageTransform({x = 0, y = 0})
                pos1 = self.ui.view:screenToPageTransform({x = self.ui.view.visible_area.w, y = self.ui.view.visible_area.h})
            else
                pos0 = {x = 0, y = 0, page = current_page}
                pos1 = {x = 9999, y = 9999, page = current_page}
            end
            
            return self.ui.document:getTextFromPositions(pos0, pos1)
        end)
        
        if method1_success and selected_text and selected_text.text then
            page_text = selected_text.text
            
            -- Clear selection
            if self.ui.rolling then
                self.ui.document:clearSelection()
            else
                if self.ui.view and self.ui.view.highlight and self.ui.view.highlight.temp then
                    self.ui.view.highlight.temp = {}
                end
            end
            UIManager:setDirty(self.ui.dialog, "ui")
        end
        
        -- Fallback to book description
        if page_text == "" then
            local DocSettings = require("docsettings")
            local doc_settings = DocSettings:open(self.ui.document.file)
            local doc_props = doc_settings:child("doc_props")
            
            local description = doc_props:readSetting("description")
            if description and description ~= "" then
                page_text = description
            else
                local title = doc_props:readSetting("title") or self.ui.document:getProps().title or "Unknown Book"
                page_text = string.format("An artistic scene inspired by the book '%s'", title)
            end
        end
        
        return page_text
    end)
    
    if not success then
        logger.err("SleepScreenAI: Extraction failed:", result)
        return nil
    end
    
    return result
end

function SleepScreenAI:generateFromHighlightedText(highlighted_text)
    logger.info("SleepScreenAI: ========== Starting Image Generation from Highlight ==========")
    logger.info("SleepScreenAI: Highlighted text length:", string.len(highlighted_text))
    
    -- Show persistent loading splash screen
    local loading_msg = InfoMessage:new{
        text = _("🎨 Generating AI Image from highlighted text...\n\nThis may take 10-15 seconds.\nPlease wait."),
        icon = "notice-info",
    }
    UIManager:show(loading_msg)
    UIManager:forceRePaint()
    
    local success, err = pcall(function()
        -- Get metadata for filename
        local metadata_success, metadata = pcall(function()
            return self:getBookMetadata()
        end)
        
        if not metadata_success or not metadata then
            metadata = {
                title = "Highlighted_Text",
                authors = "Unknown",
                current_page = 0,
                percent_finished = 0,
            }
        end
        
        logger.info("SleepScreenAI: Step 1/3 - Generating prompt from highlighted text...")
        local prompt = self:generateImagePrompt(metadata, highlighted_text)
        if not prompt then
            logger.err("SleepScreenAI: FAILED - Could not generate prompt")
            UIManager:close(loading_msg)
            UIManager:show(InfoMessage:new{
                text = _("Failed to create prompt. Please try again.")
            })
            return
        end
        
        logger.info("SleepScreenAI: SUCCESS - Generated prompt")
        
        logger.info("SleepScreenAI: Step 2/3 - Calling Gemini API...")
        local api_success, result = self:callGeminiImageAPI(prompt, metadata)
        
        -- Close loading splash screen
        UIManager:close(loading_msg)
        
        if api_success then
            logger.info("SleepScreenAI: Step 3/3 - SUCCESS! Showing preview...")
            
            -- Show preview dialog with set/cancel options
            self:showImagePreview(result, metadata)
        else
            logger.err("SleepScreenAI: Step 2/3 - FAILED - API call unsuccessful")
            logger.err("SleepScreenAI: Error details:", result or "Unknown error")
            UIManager:show(InfoMessage:new{
                text = T(_("❌ Failed to generate image:\n\n%1"), result or "Unknown error"),
                timeout = 5
            })
        end
    end)
    
    if not success then
        -- Close loading splash screen on crash
        if loading_msg then
            UIManager:close(loading_msg)
        end
        
        logger.err("SleepScreenAI: CRITICAL ERROR - Image generation crashed:", err)
        UIManager:show(InfoMessage:new{
            text = _("❌ Image generation failed.\n\nPlease check the logs."),
            timeout = 5
        })
    end
end

function SleepScreenAI:showImagePreview(image_path, metadata)
    local success, err = pcall(function()
        local ImageViewer = require("ui/widget/imageviewer")
        local ButtonDialogTitle = require("ui/widget/buttondialogtitle")
        
        logger.info("SleepScreenAI: Opening image preview for:", image_path)
        
        -- Create buttons for the dialog
        local buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:show(InfoMessage:new{
                            text = _("Image saved but not set as sleep screen")
                        })
                    end,
                },
                {
                    text = _("Set as Sleep Screen"),
                    is_enter_default = true,
                    callback = function()
                        local set_success = self:setSleepScreenDirect(image_path)
                        if set_success then
                            UIManager:show(InfoMessage:new{
                                text = _("✅ Image set as sleep screen!\n\nYour image will display when device sleeps."),
                                timeout = 3
                            })
                        else
                            UIManager:show(InfoMessage:new{
                                text = _("❌ Failed to set sleep screen. Please check the logs."),
                                timeout = 5
                            })
                        end
                    end,
                },
            }
        }
        
        -- Create title text
        local title = T(_("Preview: %1 (Page %2)"), metadata.title, tostring(metadata.current_page))
        
        -- Show button dialog with image
        local button_dialog = ButtonDialogTitle:new{
            title = title,
            title_align = "center",
            buttons = buttons,
        }
        
        -- First show the button dialog
        UIManager:show(button_dialog)
        
        -- Then show the image viewer on top
        local image_viewer = ImageViewer:new{
            file = image_path,
            with_title_bar = false,
            fullscreen = false,
        }
        UIManager:show(image_viewer)
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to show image preview:", err)
        UIManager:show(InfoMessage:new{
            text = _("Failed to show preview. Image was saved successfully.")
        })
    end
end

function SleepScreenAI:generateImagePrompt(metadata, page_content)
    local success, result = pcall(function()
        -- Clean up the page content aggressively
        local cleaned_content = page_content
        
        -- Remove control characters (ASCII 0-31) - REMOVE, don't replace with space!
        for i = 0, 31 do
            if i ~= 32 then  -- Keep space character (32)
                cleaned_content = cleaned_content:gsub(string.char(i), "")
            end
        end
        
        -- Remove high ASCII / UTF-8 continuation bytes that show as �
        for i = 127, 255 do
            cleaned_content = cleaned_content:gsub(string.char(i), "")
        end
        
        -- Now add spaces for quotes and brackets (these legitimately need spaces)
        cleaned_content = cleaned_content:gsub('"', ' ')
        cleaned_content = cleaned_content:gsub("'", ' ')
        cleaned_content = cleaned_content:gsub("`", ' ')
        cleaned_content = cleaned_content:gsub("%[", ' ')
        cleaned_content = cleaned_content:gsub("%]", ' ')
        cleaned_content = cleaned_content:gsub("{", ' ')
        cleaned_content = cleaned_content:gsub("}", ' ')
        cleaned_content = cleaned_content:gsub("%(", ' ')
        cleaned_content = cleaned_content:gsub("%)", ' ')
        cleaned_content = cleaned_content:gsub("<", ' ')
        cleaned_content = cleaned_content:gsub(">", ' ')
        
        -- Normalize whitespace AFTER all replacements
        cleaned_content = cleaned_content:gsub("%s+", " ")
        
        -- Trim leading/trailing spaces
        cleaned_content = cleaned_content:match("^%s*(.-)%s*$")
        
        -- Limit length to avoid token limits
        if string.len(cleaned_content) > 1000 then
            cleaned_content = cleaned_content:sub(1, 1000) .. "..."
        end
        
        logger.info("SleepScreenAI: Cleaned content length:", string.len(cleaned_content))
        logger.info("SleepScreenAI: Cleaned content preview:", cleaned_content:sub(1, 150))
        
        local is_color = CONFIG.IS_COLOR_EINK
        local template = is_color and CONFIG.PROMPT_TEMPLATES.COLOR or CONFIG.PROMPT_TEMPLATES.BW
        
        local full_prompt = string.format(template, cleaned_content)
        
        logger.info("SleepScreenAI: ========== FULL PROMPT ==========")
        logger.info("SleepScreenAI: " .. full_prompt)
        logger.info("SleepScreenAI: =====================================")
        
        return full_prompt

    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to generate prompt:", result)
        return nil
    end
    
    return result
end

function SleepScreenAI:checkExistingImage(metadata)
    local success, result = pcall(function()
        local lfs = require("libs/libkoreader-lfs")
        local safe_title = metadata.title:gsub("[^%w]", "_"):sub(1, 30)
        local page = tostring(metadata.current_page)
        
        -- Check for files matching the title and page pattern (both .jpeg and .txt)
        for file in lfs.dir(self.images_dir) do
            if file ~= "." and file ~= ".." then
                -- Check for .jpeg or .txt files with matching title and page
                if (file:match("%.jpeg$") or file:match("%.txt$")) and 
                   file:find(safe_title, 1, true) and 
                   file:find("_" .. page .. "[._]") then
                    return self.images_dir .. "/" .. file
                end
            end
        end
        
        return nil
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to check existing image:", result)
        return nil
    end
    
    return result
end

function SleepScreenAI:onGenerateSleepImage()
    local success, err = pcall(function()
        if not self.ui.document then
            UIManager:show(InfoMessage:new{
                text = _("Please open a book first")
            })
            return
        end
        
        -- Use CONFIG values directly
        local api_key = CONFIG.API_KEY
        
        if not api_key or api_key == "" then
            UIManager:show(InfoMessage:new{
                text = _("Please configure your API key in the CONFIG section of main.lua")
            })
            return
        end
        
        NetworkMgr:runWhenOnline(function()
            Trapper:wrap(function()
                local metadata_success, metadata = pcall(function()
                    return self:getBookMetadata()
                end)
                
                if not metadata_success or not metadata then
                    logger.err("SleepScreenAI: Failed to get metadata:", metadata)
                    UIManager:show(InfoMessage:new{
                        text = _("Failed to get book metadata. Please try again.")
                    })
                    return
                end
                
                -- Check if image already exists for this book and page
                local existing_file = self:checkExistingImage(metadata)
                if existing_file then
                    UIManager:show(ConfirmBox:new{
                        text = T(_("An image already exists for this book and page.\n\n%1\n\nGenerate a new one anyway?"), existing_file),
                        ok_text = _("Generate New"),
                        ok_callback = function()
                            self:generateNewImage(metadata)
                        end,
                        cancel_text = _("Keep Existing"),
                    })
                    return
                end
                
                -- No existing image, proceed with generation
                self:generateNewImage(metadata)
            end)
        end)
    end)
    
    if not success then
        logger.err("SleepScreenAI: Generation failed:", err)
        UIManager:show(InfoMessage:new{
            text = _("An error occurred. Please check the logs.")
        })
    end
    
    return true
end

function SleepScreenAI:generateNewImage(metadata)
    logger.info("SleepScreenAI: ========== Starting Image Generation ==========")
    logger.info("SleepScreenAI: Book:", metadata.title)
    logger.info("SleepScreenAI: Page:", metadata.current_page)
    
    -- Show persistent loading splash screen
    local loading_msg = InfoMessage:new{
        text = _("🎨 Generating AI Image...\n\nThis may take 10-15 seconds.\nPlease wait."),
        icon = "notice-info",
    }
    UIManager:show(loading_msg)
    UIManager:forceRePaint()
    
    local success, err = pcall(function()
        logger.info("SleepScreenAI: Step 1/4 - Extracting page content...")
        local page_content = self:getCurrentPageContent()
        
        if not page_content or page_content == "" then
            logger.err("SleepScreenAI: FAILED - No page content extracted")
            logger.info("SleepScreenAI: Troubleshooting: Try a different page with text content")
            UIManager:show(InfoMessage:new{
                text = _("Could not extract page content. Please try again.")
            })
            return
        end
        
        logger.info("SleepScreenAI: SUCCESS - Extracted", string.len(page_content), "characters")
        logger.info("SleepScreenAI: First 100 chars:", page_content:sub(1, 100))
        
        logger.info("SleepScreenAI: Step 2/4 - Generating prompt...")
        local prompt = self:generateImagePrompt(metadata, page_content)
        if not prompt then
            logger.err("SleepScreenAI: FAILED - Could not generate prompt")
            UIManager:show(InfoMessage:new{
                text = _("Failed to create prompt. Please try again.")
            })
            return
        end
        
        logger.info("SleepScreenAI: SUCCESS - Generated prompt (", string.len(prompt), "chars)")
        logger.info("SleepScreenAI: Prompt preview:", prompt:sub(1, 150) .. "...")
        
        logger.info("SleepScreenAI: Step 3/4 - Calling Gemini API...")
        local api_success, result = self:callGeminiImageAPI(prompt, metadata)
        
        -- Close loading splash screen
        UIManager:close(loading_msg)
        
        if api_success then
            logger.info("SleepScreenAI: Step 4/4 - SUCCESS! Showing preview...")
            
            -- Show preview dialog with set/cancel options (same as highlight flow)
            self:showImagePreview(result, metadata)
        else
            logger.err("SleepScreenAI: Step 3/4 - FAILED - API call unsuccessful")
            logger.err("SleepScreenAI: Error details:", result or "Unknown error")
            logger.info("SleepScreenAI: ========== Generation Failed ==========")
            UIManager:show(InfoMessage:new{
                text = T(_("❌ Failed to generate image:\n\n%1"), result or "Unknown error"),
                timeout = 5
            })
        end
    end)
    
    if not success then
        -- Close loading splash screen on crash
        if loading_msg then
            UIManager:close(loading_msg)
        end
        
        logger.err("SleepScreenAI: CRITICAL ERROR - Image generation crashed:", err)
        logger.err("SleepScreenAI: Stack trace:", debug.traceback())
        logger.info("SleepScreenAI: ========== Generation Crashed ==========")
        UIManager:show(InfoMessage:new{
            text = _("❌ Image generation failed.\n\nPlease check the logs."),
            timeout = 5
        })
    end
end

function SleepScreenAI:callGeminiImageAPI(prompt, metadata)
    local success, result, error_msg = pcall(function()
        -- Use CONFIG values directly
        local api_key = CONFIG.API_KEY
        local model = CONFIG.DEFAULT_MODEL
        
        local json = require("json")
        
        logger.info("SleepScreenAI: ---------- API Call Details ----------")
        logger.info("SleepScreenAI: Model:", model)
        logger.info("SleepScreenAI: Model source: CONFIG (main.lua)")
        logger.info("SleepScreenAI: API Key length:", string.len(api_key or ""))
        logger.info("SleepScreenAI: API Key source: CONFIG (main.lua)")
        logger.info("SleepScreenAI: Prompt length:", string.len(prompt))
        
        -- Use Gemini 2.5 Flash Image API format
        local request_table = {
            contents = {
                {
                    parts = {
                        {text = prompt}
                    }
                }
            },
            generationConfig = {
                responseModalities = {"IMAGE"},
                imageConfig = {aspectRatio = "3:4"}
            }
        }
        
        logger.info("SleepScreenAI: ========== FULL API REQUEST ==========")
        logger.info("SleepScreenAI: Request structure:")
        logger.info("SleepScreenAI: " .. json.encode(request_table))
        logger.info("SleepScreenAI: =====================================")
        
        local requestBody = json.encode(request_table)
        
        local headers = {
            ["Content-Type"] = "application/json",
            ["x-goog-api-key"] = api_key,
        }
        
        -- Use Gemini generateContent endpoint
        local url = string.format("https://generativelanguage.googleapis.com/v1beta/models/%s:generateContent", model)
        
        local http = require("socket.http")
        local ltn12 = require("ltn12")
        
        logger.info("SleepScreenAI: Sending HTTP POST request to Imagen...")
        logger.info("SleepScreenAI: Request URL:", url)
        logger.info("SleepScreenAI: Request body length:", string.len(requestBody))
        
        local response_body = {}
        local res, code, response_headers = http.request{
            url = url,
            method = "POST",
            headers = headers,
            source = ltn12.source.string(requestBody),
            sink = ltn12.sink.table(response_body)
        }
        
        logger.info("SleepScreenAI: HTTP Response received")
        logger.info("SleepScreenAI: Response code:", code)
        logger.info("SleepScreenAI: Response success:", tostring(res))
        
        if not res or code ~= 200 then
            local error_details = table.concat(response_body)
            logger.err("SleepScreenAI: ========== API REQUEST FAILED ==========")
            logger.err("SleepScreenAI: HTTP Code:", code)
            logger.err("SleepScreenAI: Response body:", error_details)
            logger.err("SleepScreenAI: Possible causes:")
            logger.err("SleepScreenAI: - Invalid API key")
            logger.err("SleepScreenAI: - Invalid model name")
            logger.err("SleepScreenAI: - API quota exceeded")
            logger.err("SleepScreenAI: - Network connectivity issue")
            logger.err("SleepScreenAI: ========================================")
            return false, "API request failed with code: " .. tostring(code)
        end
        
        local response_text = table.concat(response_body)
        logger.info("SleepScreenAI: Response body length:", string.len(response_text))
        
        local parse_success, parsed = pcall(json.decode, response_text)
        
        if not parse_success then
            logger.err("SleepScreenAI: Failed to parse API response:", parsed)
            return false, "Failed to parse API response"
        end
        
        -- Extract the base64 encoded image from Gemini 2.5 response
        local base64_image = parsed.candidates and 
                            parsed.candidates[1] and 
                            parsed.candidates[1].content and
                            parsed.candidates[1].content.parts and
                            parsed.candidates[1].content.parts[1] and
                            parsed.candidates[1].content.parts[1].inlineData and
                            parsed.candidates[1].content.parts[1].inlineData.data
        
        if not base64_image then
            logger.err("SleepScreenAI: No image data in API response")
            logger.info("SleepScreenAI: Response structure:", json.encode(parsed))
            return false, "No image data in API response"
        end
        
        logger.info("SleepScreenAI: Successfully extracted base64 image, length:", string.len(base64_image))
        
        -- Decode base64 image using mime library
        logger.info("SleepScreenAI: Decoding base64 image...")
        local mime = require("mime")
        
        local decode_success, decoded_image = pcall(function()
            return mime.unb64(base64_image)
        end)
        
        if not decode_success or not decoded_image then
            logger.err("SleepScreenAI: Failed to decode base64:", decoded_image)
            return false, "Failed to decode image"
        end
        
        logger.info("SleepScreenAI: Decoded image size:", string.len(decoded_image), "bytes")
        
        -- Generate filename using pattern (change to .jpeg)
        local timestamp = os.date("%Y%m%d_%H%M%S")
        local filename_pattern = self.settings:readSetting("filename_pattern", CONFIG.DEFAULT_FILENAME_PATTERN)
        
        -- Create safe filename components
        local safe_title = metadata.title:gsub("[^%w]", "_"):sub(1, 30)
        local safe_author = metadata.authors:gsub("[^%w]", "_"):sub(1, 20)
        local page = tostring(metadata.current_page)
        local progress = tostring(math.floor(metadata.percent_finished * 100))
        
        -- Replace pattern variables
        local filename = filename_pattern
            :gsub("{title}", safe_title)
            :gsub("{author}", safe_author)
            :gsub("{page}", page)
            :gsub("{progress}", progress)
            :gsub("{timestamp}", timestamp)
        
        -- Change extension to .jpeg for images
        filename = filename:gsub("%.txt$", ".jpeg")
        if not filename:match("%.jpeg$") then
            filename = filename .. ".jpeg"
        end
        
        local filepath = self.images_dir .. "/" .. filename
        
        logger.info("SleepScreenAI: Full filepath being saved:", filepath)
        logger.info("SleepScreenAI: images_dir value:", self.images_dir)
        
        -- Save image as binary file
        local file, file_err = io.open(filepath, "wb")
        if not file then
            logger.err("SleepScreenAI: Failed to open file for writing:", file_err)
            return false, "Failed to save file: " .. tostring(file_err)
        end
        
        local write_success, write_err = pcall(function()
            file:write(decoded_image)
            file:close()
        end)
        
        if not write_success then
            logger.err("SleepScreenAI: Failed to write to file:", write_err)
            if file then file:close() end
            return false, "Failed to write image file"
        end
        
        logger.info("SleepScreenAI: Successfully saved image to:", filepath)
        
        -- Convert filepath to absolute before returning
        if filepath:sub(1, 2) == "./" then
            -- Get absolute working directory
            local lfs = require("libs/libkoreader-lfs")
            local cwd = lfs.currentdir()
            filepath = cwd .. "/" .. filepath:sub(3)
            logger.info("SleepScreenAI: Converted saved path to absolute:", filepath)
        end
        
        -- Also save metadata file with .txt extension
        local meta_filename = filename:gsub("%.jpeg$", ".txt")
        local meta_filepath = self.images_dir .. "/" .. meta_filename
        
        local meta_file = io.open(meta_filepath, "w")
        if meta_file then
            meta_file:write("=== Sleep Screen Image ===\n\n")
            meta_file:write("Book: " .. metadata.title .. "\n")
            meta_file:write("Author: " .. metadata.authors .. "\n")
            meta_file:write("Page: " .. page .. "\n")
            meta_file:write("Progress: " .. progress .. "%\n")
            meta_file:write("Generated: " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n")
            meta_file:write("Image file: " .. filename .. "\n\n")
            meta_file:write("Prompt used:\n" .. prompt)
            meta_file:close()
            logger.info("SleepScreenAI: Metadata saved to:", meta_filepath)
        end
        
        return true, filepath
    end)
    
    if not success then
        logger.err("SleepScreenAI: API call failed with exception:", result)
        return false, "API call failed: " .. tostring(result)
    end
    
    return result, error_msg
end

function SleepScreenAI:setSleepScreenDirect(image_path)
    -- Directly set sleep screen without showing dialog
    local success, err = pcall(function()
        logger.info("SleepScreenAI: Setting sleep screen to:", image_path)
        
        -- Convert to absolute path if needed
        local abs_path = image_path
        if image_path:sub(1, 2) == "./" then
            -- Relative path starting with ./ - remove ./ and prepend data dir
            abs_path = DataStorage:getDataDir() .. "/" .. image_path:sub(3)
            logger.info("SleepScreenAI: Converted relative path to absolute:", abs_path)
        elseif image_path:sub(1, 1) ~= "/" then
            -- Doesn't start with / (not already absolute) - make it absolute
            abs_path = DataStorage:getDataDir() .. "/" .. image_path
            logger.info("SleepScreenAI: Converted to absolute path:", abs_path)
        else
            logger.info("SleepScreenAI: Path is already absolute:", abs_path)
        end
        
        -- Verify file exists
        local lfs = require("libs/libkoreader-lfs")
        local file_exists = lfs.attributes(abs_path, "mode") ~= nil
        logger.info("SleepScreenAI: File exists check:", file_exists, "at:", abs_path)
        
        if not file_exists then
            logger.err("SleepScreenAI: Image file does not exist at:", abs_path)
            return false
        end
        
        -- Set the screensaver image in KOReader settings
        local screensaver_type = G_reader_settings:readSetting("screensaver_type")
        logger.info("SleepScreenAI: Current screensaver type:", tostring(screensaver_type))
        
        -- Set to your patched screensaver type
        G_reader_settings:saveSetting("screensaver_type", "ai_generated")
        logger.info("SleepScreenAI: Set screensaver type to: ai_generated")
        
        -- Set the image file path with absolute path
        G_reader_settings:saveSetting("screensaver_image", abs_path)
        logger.info("SleepScreenAI: Set screensaver_image to:", abs_path)
        
        -- Also disable any conflicting settings
        G_reader_settings:delSetting("screensaver_show_message")
        G_reader_settings:saveSetting("screensaver_stretch_images", true)
        logger.info("SleepScreenAI: Disabled conflicting settings")
        
        -- Save to disk
        G_reader_settings:flush()
        logger.info("SleepScreenAI: Settings flushed to disk")
        -- Trigger screensaver mode refresh + preload
        logger.info("SleepScreenAI: Reloading and resetting screensaver..")
        -- Force screensaver preload/cache (exactly what manual UI does)
        -- Force screensaver reload (KOReader's actual screensaver module)
        -- Trigger ReaderUI screensaver refresh (self.ui = ReaderUI)

        -- Verify settings were saved
        local saved_image = G_reader_settings:readSetting("screensaver_image")
        local saved_type = G_reader_settings:readSetting("screensaver_type")
        logger.info("SleepScreenAI: Verification - saved image:", tostring(saved_image))
        logger.info("SleepScreenAI: Verification - saved type:", tostring(saved_type))
        
        if saved_type ~= "image_file" or saved_image ~= abs_path then
            logger.err("SleepScreenAI: Settings verification failed!")
            logger.err("SleepScreenAI: Expected type: image_file, got:", tostring(saved_type))
            logger.err("SleepScreenAI: Expected path:", abs_path, "got:", tostring(saved_image))
            return false
        end
        
        logger.info("SleepScreenAI: Sleep screen successfully configured!")
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to set sleep screen:", err)
        return false
    end
    
    return true
end

function SleepScreenAI:setSleepScreen(image_path)
    -- Legacy function - kept for compatibility
    self:setSleepScreenDirect(image_path)
end

function SleepScreenAI:viewGeneratedImages()
    local success, err = pcall(function()
        local lfs = require("libs/libkoreader-lfs")
        local FileChooser = require("ui/widget/filechooser")
        
        -- Check if directory exists and is readable
        local attr = lfs.attributes(self.images_dir)
        if not attr then
            UIManager:show(InfoMessage:new{
                text = _("Images directory does not exist yet. Generate an image first.")
            })
            return
        end
        
        local file_chooser = FileChooser:new{
            title = _("Generated Sleep Screen Images"),
            path = self.images_dir,
            show_hidden = false,
            show_filesize = true,
        }
        
        UIManager:show(file_chooser)
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to open images directory:", err)
        UIManager:show(InfoMessage:new{
            text = _("Failed to open images directory. Please check the logs.")
        })
    end
end


function SleepScreenAI:onFlushSettings()
    local success, err = pcall(function()
        self.settings:flush()
    end)
    
    if not success then
        logger.err("SleepScreenAI: Failed to flush settings:", err)
    end
end

return SleepScreenAI
