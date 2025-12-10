# Visual Element Detection Service
# Uses OCR and Vision API to find interactive elements from screenshots
# Simulates human visual perception to detect elements that may not be easily found via DOM

require "base64"
require "openai"
require "tempfile"

begin
  require "rtesseract"
  OCR_AVAILABLE = true
rescue LoadError
  OCR_AVAILABLE = false
end

class VisualElementDetectionService
  def initialize(browser_or_service)
    # Accept either a browser instance or a browser service
    # Check for BrowserService by looking for screenshot_base64 method (more specific)
    if browser_or_service.respond_to?(:screenshot_base64)
      @browser_service = browser_or_service
      @browser = browser_or_service.instance_variable_get(:@browser)
    elsif browser_or_service.respond_to?(:evaluate)
      # Direct browser access (Ferrum browser)
      @browser = browser_or_service
      @browser_service = nil
    else
      # Fallback: assume it's a browser service and try to get internal browser
      @browser_service = browser_or_service
      @browser = browser_or_service.instance_variable_get(:@browser) rescue nil
    end
    
    @openai_client = OpenAIClient.client
  end

  # Main method to detect elements visually
  def detect_elements(options: {})
    detected_elements = []
    
    begin
      # Capture screenshot
      screenshot_data = capture_screenshot(full_page: options[:full_page] || false)
      unless screenshot_data
        Rails.logger.warn("Visual detection: Screenshot capture returned nil")
        return []
      end
      Rails.logger.info("Visual detection: Screenshot captured (#{screenshot_data.length} base64 chars)")
      
      # Extract domain for context
      current_url = get_current_url
      domain = extract_domain(current_url) if current_url
      
      # Strategy 1: OCR text extraction (only if available)
      if options[:use_ocr] != false && OCR_AVAILABLE
        Rails.logger.info("Visual detection: Attempting OCR detection")
        ocr_elements = detect_via_ocr(screenshot_data)
        Rails.logger.info("Visual detection: OCR found #{ocr_elements.length} elements")
        detected_elements.concat(ocr_elements)
      elsif options[:use_ocr] != false
        Rails.logger.warn("Visual detection: OCR requested but not available (rtesseract gem missing)")
      end
      
      # Strategy 2: Vision API element detection
      if options[:use_vision_api] != false
        Rails.logger.info("Visual detection: Attempting Vision API detection")
        vision_elements = detect_via_vision_api(screenshot_data, domain: domain)
        Rails.logger.info("Visual detection: Vision API found #{vision_elements.length} elements")
        detected_elements.concat(vision_elements)
      end
      
      Rails.logger.info("Visual detection: Total raw elements before mapping: #{detected_elements.length}")
      
      # Map visual coordinates to DOM elements
      mapped_elements = map_to_dom_elements(detected_elements, current_url)
      
      Rails.logger.info("Visual detection: Mapped elements: #{mapped_elements.length}")
      
      mapped_elements.uniq { |e| e[:selector] || e[:text] }
    rescue => e
      Rails.logger.warn("Visual element detection failed: #{e.message}")
      Rails.logger.warn("Visual detection error backtrace: #{e.backtrace.first(5).join("\n")}") if e.backtrace
      []
    end
  end

  private

  def capture_screenshot(full_page: false)
    begin
      if @browser_service
        base64_result = @browser_service.screenshot_base64(full_page: full_page)
        if base64_result
          # Verify it's actually base64 (not already decoded or double-encoded)
          # Check if it looks like valid base64 (alphanumeric + / + =)
          if base64_result.match?(/\A[A-Za-z0-9+\/]*={0,2}\z/)
            Rails.logger.debug("Visual detection: Screenshot captured (#{base64_result.length} base64 chars)")
            base64_result
          else
            Rails.logger.warn("Visual detection: Screenshot base64 looks invalid (contains non-base64 chars)")
            nil
          end
        else
          nil
        end
      elsif @browser
        # Direct browser access (Ferrum browser)
        # Use encoding: :binary to get raw PNG data (Ferrum returns base64 by default)
        screenshot_data = @browser.screenshot(format: :png, full: full_page, encoding: :binary)
        if screenshot_data && screenshot_data.bytesize > 0
          # Verify it's PNG before encoding
          if screenshot_data.bytesize >= 8 && screenshot_data[0..7] == "\x89PNG\r\n\x1a\n".b
            base64_result = Base64.strict_encode64(screenshot_data)
            Rails.logger.debug("Visual detection: Screenshot captured (#{base64_result.length} base64 chars)")
            base64_result
          else
            hex_bytes = screenshot_data[0..7].bytes.map { |b| "%02X" % b }.join(" ")
            Rails.logger.warn("Visual detection: Screenshot data is not PNG (first 8 bytes hex: #{hex_bytes})")
            nil
          end
        else
          Rails.logger.warn("Visual detection: Screenshot data is empty")
          nil
        end
      else
        Rails.logger.warn("Screenshot capture failed: No browser or browser_service available")
        nil
      end
    rescue => e
      Rails.logger.warn("Screenshot capture failed: #{e.message}")
      Rails.logger.warn("Screenshot capture error backtrace: #{e.backtrace.first(3).join("\n")}") if e.backtrace
      nil
    end
  end

  def get_current_url
    begin
      if @browser_service
        @browser_service.current_url
      else
        @browser.current_url
      end
    rescue
      nil
    end
  end

  def extract_domain(url)
    return nil unless url
    URI.parse(url).host rescue nil
  end

  # Strategy 1: OCR text extraction
  def detect_via_ocr(screenshot_base64)
    elements = []
    temp_file = nil
    
    begin
      return elements unless screenshot_base64 && screenshot_base64.length > 100
      return elements unless OCR_AVAILABLE
      
      # Clean base64 string (remove data URI prefix if present)
      clean_base64 = screenshot_base64.gsub(/^data:image\/[^;]+;base64,/, '')
      
      # Check if base64 string looks valid
      unless clean_base64 && clean_base64.length > 100 && clean_base64.match?(/\A[A-Za-z0-9+\/]*={0,2}\z/)
        Rails.logger.warn("OCR: Invalid base64 format (length: #{clean_base64&.length || 0})")
        return elements
      end
      
      # Decode base64 to get PNG binary data
      begin
        screenshot_data = Base64.decode64(clean_base64)
      rescue => e
        Rails.logger.warn("OCR: Failed to decode base64: #{e.message}")
        return elements
      end
      
      # Validate it's actually PNG image data (PNG magic bytes: 89 50 4E 47 0D 0A 1A 0A)
      if screenshot_data.bytesize < 8
        Rails.logger.warn("OCR: Decoded data too short (#{screenshot_data.bytesize} bytes, need at least 8)")
        return elements
      end
      
      png_signature = "\x89PNG\r\n\x1a\n".b
      first_8_bytes = screenshot_data[0..7]
      
      unless first_8_bytes == png_signature
        # Show first 8 bytes in hex and ASCII for debugging
        hex_bytes = first_8_bytes.bytes.map { |b| "%02X" % b }.join(" ")
        ascii_bytes = first_8_bytes.bytes.map { |b| (b >= 32 && b < 127) ? b.chr : '.' }.join
        Rails.logger.warn("OCR: Invalid PNG signature.")
        Rails.logger.warn("OCR: Expected (hex): 89 50 4E 47 0D 0A 1A 0A")
        Rails.logger.warn("OCR: Got (hex): #{hex_bytes}")
        Rails.logger.warn("OCR: Got (ASCII): #{ascii_bytes.inspect}")
        Rails.logger.warn("OCR: Base64 length: #{clean_base64.length}, first 20 chars: #{clean_base64[0..19]}")
        Rails.logger.warn("OCR: This suggests the base64 might be double-encoded or the screenshot data is not PNG")
        return elements
      end
      
      # Write PNG binary data to temp file (no conversion needed - it's already PNG)
      temp_file = Tempfile.new(['screenshot', '.png'])
      temp_file.binmode
      temp_file.write(screenshot_data)
      temp_file.flush
      temp_file_path = File.expand_path(temp_file.path)
      temp_file.close
      
      # Verify file was written correctly
      unless File.exist?(temp_file_path) && File.size(temp_file_path) > 0
        Rails.logger.warn("OCR: Temp file invalid: #{temp_file_path} (size: #{File.exist?(temp_file_path) ? File.size(temp_file_path) : 0})")
        return elements
      end
      
      # Use rtesseract for OCR - ensure we're passing a string path, not base64
      file_path_string = temp_file_path.to_s
      ocr_result = RTesseract.new(file_path_string)
      text = ocr_result.to_s
      
      # Get bounding boxes for text regions
      # RTesseract.words can return different formats depending on version
      words = begin
        ocr_result.words
      rescue => e
        Rails.logger.warn("OCR: Failed to get words: #{e.message}")
        []
      end
      
      words.each do |word|
        # Handle both word objects and strings
        # Check String first to avoid calling methods on strings
        begin
          word_text = if word.is_a?(String)
            word
          elsif word.respond_to?(:text)
            word.text
          elsif word.respond_to?(:to_s)
            word.to_s
          else
            nil
          end
        rescue => e
          Rails.logger.warn("OCR: Error extracting text from word object: #{e.message}, word class: #{word.class}")
          next
        end
        
        next if word_text.nil? || !word_text.respond_to?(:strip) || word_text.strip.length < 2
        
        # Common interactive text patterns
        if interactive_text?(word_text)
          # Extract position if available
          position = if word.respond_to?(:x) && word.respond_to?(:y)
            {
              x: word.x,
              y: word.y,
              width: word.respond_to?(:w) ? word.w : 50,
              height: word.respond_to?(:h) ? word.h : 20
            }
          else
            {}
          end
          
          elements << {
            text: word_text.strip,
            position: position,
            confidence: word.respond_to?(:confidence) ? (word.confidence || 0.7) : 0.6,
            detection_method: 'ocr'
          }
        end
      end
      
      # Fallback: extract keywords from full text if no words found
      if elements.empty? && text && text.length > 10
        interactive_keywords = extract_interactive_keywords(text)
        interactive_keywords.each do |keyword|
          elements << {
            text: keyword,
            detection_method: 'ocr',
            confidence: 0.6
          }
        end
      end
    rescue => e
      Rails.logger.warn("OCR detection failed: #{e.message}")
      Rails.logger.warn("OCR error backtrace: #{e.backtrace.first(5).join("\n")}") if e.backtrace
    ensure
      if temp_file
        begin
          temp_file_path = temp_file.path
          temp_file.unlink if temp_file_path && File.exist?(temp_file_path)
        rescue => e
          Rails.logger.warn("Failed to cleanup temp file: #{e.message}")
        end
      end
    end
    
    elements
  end

  # Strategy 2: Vision API element detection
  def detect_via_vision_api(screenshot_base64, domain: nil)
    elements = []
    
    begin
      prompt = <<~PROMPT
        Analyze this webpage screenshot and identify ALL interactive UI elements. PAY SPECIAL ATTENTION TO:
        
        1. **INPUT FIELDS** (HIGHEST PRIORITY): Any text input boxes, search bars, form fields where a user can type text. These are usually rectangular boxes with placeholder text like "Search", "Enter...", etc.
        
        2. **BUTTONS**: Clickable buttons with text or icons
        
        3. **LINKS**: Clickable text that navigates to other pages
        
        4. **MODALS/OVERLAYS**: If there's a popup, modal, or overlay visible, identify ALL elements inside it, especially input fields
        
        5. **DROPDOWN MENUS**: Any expanded menus or dropdowns
        
        For each element, provide:
        - type: "input" for text fields, "search_input" for search boxes, "button", "link", "dropdown", "menu"
        - text: The visible text, placeholder, or label
        - position: {"x": center_x, "y": center_y, "width": width, "height": height}
        - purpose: What it does (e.g., "search input - type search query here", "submit button", "navigation link")
        
        IMPORTANT: 
        - If you see a search modal/overlay with an input field, mark that input as "search_input" type
        - Input fields are CRITICAL for task completion - don't miss them
        - Return coordinates as the CENTER of the element
        
        Return results as a JSON object with an "elements" array:
        {
          "elements": [
            {
              "type": "input|search_input|button|link|dropdown|menu",
              "text": "visible text or placeholder",
              "position": {"x": 100, "y": 50, "width": 80, "height": 30},
              "purpose": "description"
            }
          ]
        }
      PROMPT
      
      # Ensure base64 string doesn't have data URI prefix
      clean_base64 = screenshot_base64.gsub(/^data:image\/[^;]+;base64,/, '')
      
      # Validate base64 string exists and has reasonable length
      unless clean_base64 && clean_base64.length > 100
        Rails.logger.warn("Vision API: Invalid base64 string (length: #{clean_base64&.length || 0}, need > 100)")
        return elements
      end
      
      # Validate base64 decodes to valid PNG (no conversion needed - screenshot is already PNG)
      begin
        decoded = Base64.decode64(clean_base64)
        
        # PNG signature is 8 bytes: 89 50 4E 47 0D 0A 1A 0A
        # Check if we have at least 8 bytes
        if decoded.bytesize < 8
          Rails.logger.warn("Vision API: Decoded data too short (#{decoded.bytesize} bytes, need at least 8)")
          Rails.logger.warn("Vision API: Base64 length: #{clean_base64.length}, first 50 chars: #{clean_base64[0..49]}")
          return elements
        end
        
        png_signature = "\x89PNG\r\n\x1a\n".b
        first_8_bytes = decoded[0..7]
        
        unless first_8_bytes == png_signature
          # Show first 8 bytes in hex for debugging
          hex_bytes = first_8_bytes.bytes.map { |b| "%02X" % b }.join(" ")
          expected_hex = "89 50 4E 47 0D 0A 1A 0A"
          Rails.logger.warn("Vision API: Invalid PNG signature.")
          Rails.logger.warn("Vision API: Expected (hex): #{expected_hex}")
          Rails.logger.warn("Vision API: Got (hex): #{hex_bytes}")
          Rails.logger.warn("Vision API: Base64 length: #{clean_base64.length}, first 50 chars: #{clean_base64[0..49]}")
          Rails.logger.warn("Vision API: Decoded size: #{decoded.bytesize} bytes")
          return elements
        end
      rescue => e
        Rails.logger.warn("Vision API: Failed to decode base64: #{e.message}")
        Rails.logger.warn("Vision API: Base64 length: #{clean_base64.length}, first 50 chars: #{clean_base64[0..49]}")
        return elements
      end
      
      begin
        response = @openai_client.chat(
          parameters: {
            model: "gpt-4o",
            messages: [
              {
                role: "user",
                content: [
                  {
                    type: "text",
                    text: prompt
                  },
                  {
                    type: "image_url",
                    image_url: {
                      url: "data:image/png;base64,#{clean_base64}"
                    }
                  }
                ]
              }
            ],
            response_format: { type: "json_object" },
            temperature: 0.3,
            max_tokens: 2000
          }
        )
      rescue Faraday::ClientError => e
        error_body = e.response[:body] rescue nil
        Rails.logger.warn("Vision API request failed: #{e.message}")
        Rails.logger.warn("Vision API error body: #{error_body}") if error_body
        return elements
      end
      
      content = response.dig("choices", 0, "message", "content")
      return [] unless content
      
      # Handle different response formats
      # Since we're using json_object format, expect an object with an "elements" key
      parsed = JSON.parse(content)
      vision_elements = if parsed.is_a?(Array)
        parsed
      elsif parsed.is_a?(Hash)
        parsed["elements"] || parsed["items"] || parsed["detections"] || []
      else
        []
      end
      
      vision_elements.each do |el|
        elements << {
          type: el["type"] || "unknown",
          text: el["text"] || el["label"] || "",
          position: el["position"] || {},
          purpose: el["purpose"] || "",
          confidence: el["confidence"] || 0.8,
          detection_method: 'vision_api'
        }
      end
      
    rescue => e
      Rails.logger.warn("Vision API detection failed: #{e.message}")
      Rails.logger.warn("Vision API error backtrace: #{e.backtrace.first(3).join("\n")}") if e.backtrace
    end
    
    elements
  end

  # Map visual coordinates to DOM elements
  def map_to_dom_elements(visual_elements, current_url)
    mapped = []
    
    return mapped unless visual_elements.any?
    
    begin
      # Get all DOM elements with their positions
      dom_elements_with_positions = @browser.evaluate(<<~JAVASCRIPT)
        (function() {
          const elements = [];
          const allInteractive = document.querySelectorAll('button, a, input, select, textarea, [role="button"], [role="link"], [role="menuitem"]');
          
          allInteractive.forEach(el => {
            const rect = el.getBoundingClientRect();
            const style = window.getComputedStyle(el);
            
            if (style.display !== 'none' && rect.width > 0 && rect.height > 0) {
              elements.push({
                tag: el.tagName.toLowerCase(),
                text: (el.textContent || '').trim().substring(0, 100),
                class: el.className || '',
                id: el.id || '',
                selector: el.className ? '.' + el.className.split(' ').filter(c => c).join('.') : el.tagName.toLowerCase(),
                position: {
                  x: rect.left + window.scrollX,
                  y: rect.top + window.scrollY,
                  width: rect.width,
                  height: rect.height
                },
                href: el.href || null,
                type: el.type || null,
                placeholder: el.placeholder || null
              });
            }
          });
          
          return elements;
        })();
      JAVASCRIPT
      
      # Match visual elements to DOM elements by position and text
      visual_elements.each do |vis_el|
        vis_pos = vis_el[:position] || {}
        vis_text = (vis_el[:text] || "").downcase.strip
        
        # Find matching DOM element
        matching_dom = dom_elements_with_positions.find do |dom_el|
          dom_pos = dom_el["position"] || {}
          dom_text = (dom_el["text"] || "").downcase.strip
          
          # Check if positions overlap or are close
          position_match = if vis_pos["x"] && vis_pos["y"]
            x_overlap = (vis_pos["x"] - dom_pos["x"]).abs < 50
            y_overlap = (vis_pos["y"] - dom_pos["y"]).abs < 50
            x_overlap && y_overlap
          else
            false
          end
          
          # Check if text matches
          text_match = vis_text.length > 2 && (
            dom_text.include?(vis_text) || 
            vis_text.include?(dom_text) ||
            vis_text == dom_text
          )
          
          position_match || text_match
        end
        
        if matching_dom
          mapped << {
            tag: matching_dom["tag"],
            text: matching_dom["text"] || vis_el[:text],
            selector: matching_dom["selector"],
            class: matching_dom["class"],
            id: matching_dom["id"],
            href: matching_dom["href"],
            type: matching_dom["type"],
            placeholder: matching_dom["placeholder"],
            detection_method: vis_el[:detection_method],
            confidence: vis_el[:confidence] || 0.7,
            visual_position: vis_pos
          }
        elsif vis_text.length > 2
          # Element not found in DOM but detected visually - might be in Shadow DOM or hidden
          mapped << {
            tag: vis_el[:type] || "element",
            text: vis_el[:text],
            selector: nil,
            detection_method: vis_el[:detection_method],
            confidence: vis_el[:confidence] || 0.5,
            visual_position: vis_pos,
            note: "Element detected visually but not found in DOM - may be in Shadow DOM or dynamically loaded"
          }
        end
      end
      
    rescue => e
      Rails.logger.warn("DOM mapping failed: #{e.message}")
    end
    
    mapped
  end

  def interactive_text?(text)
    text = text.strip.downcase
    interactive_keywords = [
      'search', 'submit', 'login', 'sign in', 'sign up', 'register',
      'add to cart', 'buy', 'purchase', 'checkout', 'cart',
      'next', 'previous', 'continue', 'back', 'close',
      'menu', 'navigation', 'nav', 'home', 'about', 'contact',
      'click', 'button', 'link', 'go', 'find', 'filter', 'sort'
    ]
    
    interactive_keywords.any? { |keyword| text.include?(keyword) } ||
      text.length <= 30 && text.match?(/^[A-Z][a-z]+(\s+[A-Z][a-z]+)*$/) # Looks like button text
  end

  def extract_interactive_keywords(text)
    return [] unless text
    
    keywords = []
    interactive_patterns = [
      /\b(search|find|look\s+for)\b/i,
      /\b(login|sign\s+in|register|sign\s+up)\b/i,
      /\b(add\s+to\s+cart|buy|purchase|checkout)\b/i,
      /\b(menu|navigation|nav|home|about|contact)\b/i,
      /\b(submit|send|go|continue|next|back)\b/i
    ]
    
    interactive_patterns.each do |pattern|
      matches = text.scan(pattern)
      keywords.concat(matches.flatten.map(&:strip))
    end
    
    keywords.uniq
  end
end

