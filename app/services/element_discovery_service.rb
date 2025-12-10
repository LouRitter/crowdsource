# Interactive Element Discovery Service
# Simulates human user behavior to discover hidden/nested elements
# Uses progressive interaction strategies to reveal elements that aren't visible in initial DOM scan

class ElementDiscoveryService
  def initialize(browser_or_service)
    # Accept either a browser instance or a browser service
    if browser_or_service.respond_to?(:evaluate)
      @browser = browser_or_service
      @browser_service = nil
    else
      @browser_service = browser_or_service
      @browser = browser_or_service.instance_variable_get(:@browser)
    end
  end
  
  def hover_element(selector)
    @browser.evaluate("document.querySelector('#{selector.gsub("'", "\\'")}')?.dispatchEvent(new MouseEvent('mouseenter', {bubbles: true})); document.querySelector('#{selector.gsub("'", "\\'")}')?.dispatchEvent(new MouseEvent('mouseover', {bubbles: true}))")
    sleep(0.5)
  end

  # Main discovery method - uses multiple strategies to find elements
  def discover_elements(strategies: [:shadow_dom, :hover_reveal, :focus_reveal, :keyboard_shortcuts])
    discovered_elements = []
    
    strategies.each do |strategy|
      begin
        case strategy
        when :shadow_dom
          discovered_elements.concat(discover_shadow_dom_elements)
        when :hover_reveal
          discovered_elements.concat(discover_via_hover)
        when :focus_reveal
          discovered_elements.concat(discover_via_focus)
        when :keyboard_shortcuts
          discovered_elements.concat(discover_via_keyboard_shortcuts)
        when :click_reveal
          discovered_elements.concat(discover_via_progressive_clicks)
        when :scroll_reveal
          discovered_elements.concat(discover_via_scroll)
        when :visual_detection
          discovered_elements.concat(discover_via_visual_detection)
        end
      rescue => e
        Rails.logger.warn("Element discovery strategy #{strategy} failed: #{e.message}")
      end
    end
    
    discovered_elements.uniq { |e| e[:selector] || e[:text] }
  end

  private

  # Strategy 1: Discover elements hidden in Shadow DOM
  def discover_shadow_dom_elements
    elements = []
    
    result = @browser.evaluate(<<~JAVASCRIPT)
      (function() {
        const discovered = [];
        
        // Find all custom elements and elements with shadow roots
        const allElements = document.querySelectorAll('*');
        
        allElements.forEach(el => {
          if (el.shadowRoot) {
            // Search for interactive elements in shadow DOM
            const shadowButtons = el.shadowRoot.querySelectorAll('button, [role="button"], a, input, select, textarea, [role="link"], [role="tab"]');
            shadowButtons.forEach(btn => {
              const rect = btn.getBoundingClientRect();
              const style = window.getComputedStyle(btn);
              if (rect.width > 0 && rect.height > 0 && style.display !== 'none') {
                discovered.push({
                  tag: btn.tagName.toLowerCase(),
                  class: btn.className || '',
                  id: btn.id || '',
                  title: btn.getAttribute('title') || '',
                  'aria-label': btn.getAttribute('aria-label') || '',
                  text: (btn.textContent || '').trim().substring(0, 100),
                  'data-glean-id': btn.getAttribute('data-glean-id') || '',
                  selector: `${el.tagName.toLowerCase()}[shadow-root] > ${btn.tagName.toLowerCase()}`,
                  inShadowDOM: true,
                  hostElement: el.tagName.toLowerCase(),
                  position: { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
                });
              }
            });
          }
        });
        
        return discovered;
      })();
    JAVASCRIPT
    
    result || []
  end

  # Strategy 2: Discover elements by hovering over containers
  def discover_via_hover
    elements = []
    
    # Find containers that might reveal elements on hover
    hoverable_containers = @browser.evaluate(<<~JAVASCRIPT)
      (function() {
        const containers = [];
        const candidates = document.querySelectorAll('[class*="menu"], [class*="dropdown"], [class*="nav"], [class*="search"], button, [role="button"]');
        
        candidates.forEach(el => {
          const style = window.getComputedStyle(el);
          const rect = el.getBoundingClientRect();
          
          // Check if element is hoverable (cursor pointer, has hover styles, etc)
          if (style.cursor === 'pointer' || 
              el.classList.toString().match(/hover|menu|dropdown|nav|search/i) ||
              rect.width > 0 && rect.height > 0) {
            containers.push({
              selector: el.className ? `.${el.className.split(' ').join('.')}` : el.tagName.toLowerCase(),
              tag: el.tagName.toLowerCase(),
              id: el.id || '',
              class: el.className || '',
              text: (el.textContent || '').trim().substring(0, 50)
            });
          }
        });
        
        return containers.slice(0, 20); // Limit to first 20 to avoid too many interactions
      })();
    JAVASCRIPT
    
    (hoverable_containers || []).each do |container_info|
      begin
        selector = container_info['selector'] || container_info['class'] || container_info['tag']
        hover_element(selector)
        
        # Now scan for newly revealed elements
        revealed = @browser.evaluate(<<~JAVASCRIPT)
          (function() {
            const revealed = [];
            const allInteractive = document.querySelectorAll('button, a, input, select, textarea, [role="button"], [role="link"], [role="menuitem"], [role="tab"]');
            
            allInteractive.forEach(el => {
              const style = window.getComputedStyle(el);
              const rect = el.getBoundingClientRect();
              
              // Only capture elements that are now visible (not display:none, has dimensions)
              if (style.display !== 'none' && 
                  style.visibility !== 'hidden' &&
                  rect.width > 0 && 
                  rect.height > 0 &&
                  rect.top >= 0 && rect.top < window.innerHeight) {
                
                revealed.push({
                  tag: el.tagName.toLowerCase(),
                  class: el.className || '',
                  id: el.id || '',
                  title: el.getAttribute('title') || '',
                  text: (el.textContent || '').trim().substring(0, 100),
                  selector: el.className ? `.${el.className.split(' ').filter(c => c).join('.')}` : el.tagName.toLowerCase(),
                  position: { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
                });
              }
            });
            
            return revealed;
          })();
        JAVASCRIPT
        
        elements.concat(revealed.is_a?(Array) ? revealed : [])
      rescue => e
        # Continue if hover fails
        next
      end
    end
    
    elements
  end

  # Strategy 3: Discover elements by focusing on inputs/containers
  def discover_via_focus
    elements = []
    
    # Focus on search containers and inputs to reveal dropdowns
    focusable_elements = @browser.evaluate(<<~JAVASCRIPT)
      (function() {
        const focusable = [];
        const candidates = document.querySelectorAll('input, textarea, [class*="search"], [role="searchbox"], [contenteditable="true"]');
        
        candidates.forEach(el => {
          const rect = el.getBoundingClientRect();
          if (rect.width > 0 && rect.height > 0) {
            focusable.push({
              selector: el.className ? `.${el.className.split(' ').join('.')}` : el.tagName.toLowerCase(),
              tag: el.tagName.toLowerCase()
            });
          }
        });
        
        return focusable.slice(0, 10);
      })();
    JAVASCRIPT
    
    (focusable_elements || []).each do |el_info|
      begin
        selector = el_info['selector']
        @browser.evaluate("document.querySelector('#{selector}')?.focus()")
        sleep(0.5)
        
        # Check for revealed dropdowns/autocomplete
        revealed = @browser.evaluate(<<~JAVASCRIPT)
          (function() {
            const revealed = [];
            const dropdowns = document.querySelectorAll('[role="listbox"], [role="menu"], .dropdown, .autocomplete, .suggestions');
            
            dropdowns.forEach(dropdown => {
              const style = window.getComputedStyle(dropdown);
              if (style.display !== 'none' && dropdown.offsetWidth > 0) {
                const items = dropdown.querySelectorAll('[role="option"], [role="menuitem"], li, a, button');
                items.forEach(item => {
                  revealed.push({
                    tag: item.tagName.toLowerCase(),
                    text: (item.textContent || '').trim().substring(0, 100),
                    selector: item.className ? `.${item.className.split(' ').join('.')}` : item.tagName.toLowerCase()
                  });
                });
              }
            });
            
            return revealed;
          })();
        JAVASCRIPT
        
        elements.concat(revealed.is_a?(Array) ? revealed : [])
      rescue
        next
      end
    end
    
    elements
  end

  # Strategy 4: Try keyboard shortcuts to reveal search/commands
  def discover_via_keyboard_shortcuts
    elements = []
    
    # Common shortcuts: Ctrl+K, Cmd+K, /, Escape
    shortcuts = [
      { key: 'k', ctrl: true, description: 'Ctrl+K search' },
      { key: '/', description: '/ search' },
      { key: 'Escape', description: 'Close modals' }
    ]
    
    shortcuts.each do |shortcut|
      begin
        @browser.evaluate(<<~JAVASCRIPT)
          (function() {
            const event = new KeyboardEvent('keydown', {
              key: '#{shortcut[:key]}',
              code: '#{shortcut[:key] === 'k' ? 'KeyK' : shortcut[:key] === '/' ? 'Slash' : 'Escape'}',
              #{shortcut[:ctrl] ? 'ctrlKey: true,' : ''}
              bubbles: true,
              cancelable: true
            });
            document.dispatchEvent(event);
          })();
        JAVASCRIPT
        
        sleep(0.8) # Wait for shortcuts to trigger
        
        # Look for search inputs/modals that appeared
        revealed = @browser.evaluate(<<~JAVASCRIPT)
          (function() {
            const revealed = [];
            const searchInputs = document.querySelectorAll('input[type="search"], input[placeholder*="Search"], input[placeholder*="search"], [role="searchbox"]');
            const modals = document.querySelectorAll('[role="dialog"], .modal, .overlay');
            
            [...searchInputs, ...modals].forEach(el => {
              const style = window.getComputedStyle(el);
              const rect = el.getBoundingClientRect();
              
              if (style.display !== 'none' && rect.width > 0 && rect.height > 0) {
                revealed.push({
                  tag: el.tagName.toLowerCase(),
                  type: el.type || '',
                  placeholder: el.placeholder || '',
                  selector: el.className ? `.${el.className.split(' ').join('.')}` : el.tagName.toLowerCase(),
                  position: { x: rect.left, y: rect.top }
                });
              }
            });
            
            return revealed;
          })();
        JAVASCRIPT
        
        elements.concat(revealed.is_a?(Array) ? revealed : [])
      rescue
        next
      end
    end
    
    elements
  end

  # Strategy 5: Progressive click discovery (click containers to reveal nested elements)
  def discover_via_progressive_clicks
    # This would be called after initial scan finds potential containers
    # Implementation would track which containers have been clicked
    # and scan for newly revealed elements after each click
    []
  end

  # Strategy 6: Scroll to reveal lazy-loaded elements
  def discover_via_scroll
    elements = []
    
    # Scroll page progressively and scan for new elements
    scroll_positions = [0, 500, 1000, 1500, 2000]
    
    scroll_positions.each do |y_pos|
      begin
        @browser.evaluate("window.scrollTo(0, #{y_pos})")
        sleep(0.5)
        
        revealed = @browser.evaluate(<<~JAVASCRIPT)
          (function() {
            const revealed = [];
            const allInteractive = document.querySelectorAll('button, a, input, [role="button"]');
            
            allInteractive.forEach(el => {
              const rect = el.getBoundingClientRect();
              const style = window.getComputedStyle(el);
              
              // Elements now in viewport that weren't before
              if (rect.top >= 0 && 
                  rect.top < window.innerHeight &&
                  style.display !== 'none' &&
                  rect.width > 0) {
                
                revealed.push({
                  tag: el.tagName.toLowerCase(),
                  text: (el.textContent || '').trim().substring(0, 50),
                  selector: el.className ? `.${el.className.split(' ').filter(c => c).join('.')}` : el.tagName.toLowerCase(),
                  position: { y: rect.top + window.scrollY }
                });
              }
            });
            
            return revealed;
          })();
        JAVASCRIPT
        
        elements.concat(revealed.is_a?(Array) ? revealed : [])
      rescue
        next
      end
    end
    
    # Scroll back to top
    @browser.evaluate("window.scrollTo(0, 0)")
    sleep(0.3)
    
    elements
  end

  # Strategy 7: Visual detection using OCR and Vision API
  def discover_via_visual_detection
    elements = []
    
    begin
      # Get browser service for screenshot
      browser_service = if @browser_service
        @browser_service
      else
        # Create a minimal wrapper
        wrapper = Object.new
        wrapper.define_singleton_method(:instance_variable_get) { |var| @browser if var == :@browser }
        wrapper.define_singleton_method(:screenshot_base64) { |**opts| 
          screenshot = @browser.screenshot(format: :png, full: opts[:full_page] || false)
          Base64.strict_encode64(screenshot)
        }
        wrapper.define_singleton_method(:current_url) { @browser.current_url }
        wrapper
      end
      
      visual_service = VisualElementDetectionService.new(browser_service)
      detected = visual_service.detect_elements(
        use_ocr: true,
        use_vision_api: true,
        full_page: false # Start with viewport only for performance
      )
      
      # Convert visual detection results to discovery service format
      detected.each do |el|
        elements << {
          tag: el[:tag] || 'element',
          selector: el[:selector],
          text: el[:text] || '',
          class: el[:class] || '',
          id: el[:id] || '',
          href: el[:href],
          type: el[:type],
          placeholder: el[:placeholder],
          detection_method: el[:detection_method] || 'visual',
          confidence: el[:confidence] || 0.7,
          inShadowDOM: false,
          visual_note: el[:note]
        }
      end
      
    rescue => e
      Rails.logger.warn("Visual detection failed: #{e.message}")
    end
    
    elements
  end
end

