require "ferrum"
require "base64"

class BrowserService
  def initialize(headless: true, window_size: [1920, 1080])
    browser_options = {
      headless: headless,
      window_size: window_size,
      browser_options: {
        "no-sandbox" => nil,
        "disable-setuid-sandbox" => nil
      }
    }

    if File.exist?("/usr/bin/chromium")
      browser_options[:browser_path] = "/usr/bin/chromium"
    end

    @browser = Ferrum::Browser.new(browser_options)
  end

  def visit(url)
    @browser.goto(url)
    wait_for_network_idle
  end

  def screenshot_base64(full_page: false)
    # Ferrum's screenshot returns base64 by default, but we want binary to encode ourselves
    # Use encoding: :binary to get raw PNG data
    screenshot_data = @browser.screenshot(format: :png, full: full_page, encoding: :binary)
    
    # Verify screenshot data is actually PNG before encoding
    if screenshot_data && screenshot_data.bytesize >= 8
      png_signature = "\x89PNG\r\n\x1a\n".b
      unless screenshot_data[0..7] == png_signature
        Rails.logger.warn("BrowserService: Screenshot data is not PNG (first 8 bytes hex: #{screenshot_data[0..7].bytes.map { |b| "%02X" % b }.join(" ")})")
        Rails.logger.warn("BrowserService: Screenshot data size: #{screenshot_data.bytesize} bytes")
        return nil
      end
    end
    
    Base64.strict_encode64(screenshot_data)
  end

  def current_url
    @browser.current_url
  end

  def click_element(css_selector)
    # Handle coordinate-based selectors from visual detection
    if css_selector.to_s.start_with?("coordinates(")
      match = css_selector.match(/coordinates\((\d+),(\d+)\)/)
      if match
        x = match[1].to_i
        y = match[2].to_i
        return click_at_coordinates(x, y)
      end
    end

    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.2)
    element.click
    wait_for_network_idle
    sleep(0.5)
  end

  def click_at_coordinates(x, y)
    @browser.mouse.click(x: x, y: y)
    wait_for_network_idle
    sleep(0.5)
  end
  
  def click_at_safe_center(geometry)
    return false unless geometry.is_a?(Hash)
    
    center_x = geometry['centerX'] || geometry[:centerX]
    center_y = geometry['centerY'] || geometry[:centerY]
    
    # Fallback: calculate center from bounds
    if center_x.nil? || center_y.nil?
      x = geometry['x'] || geometry[:x] || 0
      y = geometry['y'] || geometry[:y] || 0
      width = geometry['width'] || geometry[:width] || 0
      height = geometry['height'] || geometry[:height] || 0
      
      center_x = x + (width / 2)
      center_y = y + (height / 2)
    end
    
    return false if center_x.nil? || center_y.nil?
    
    Rails.logger.info "BrowserService: Clicking at safe center (#{center_x}, #{center_y})"
    @browser.mouse.click(x: center_x.to_i, y: center_y.to_i)
    wait_for_network_idle
    sleep(0.5)
    true
  rescue => e
    Rails.logger.warn "BrowserService: Safe center click failed: #{e.message}"
    false
  end
  
  def send_keyboard_shortcut(*keys)
    @browser.keyboard.type(*keys)
    sleep(0.3)
  end

  def wait_for_element(css_selector, timeout: 3)
    start_time = Time.now
    while Time.now - start_time < timeout
      element = @browser.at_css(css_selector)
      return element if element
      sleep(0.1)
    end
    nil
  end

  def type_text(css_selector, text, delay: 0)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.2)
    element.focus
    
    if delay > 0
      text.each_char do |char|
        jitter = (delay * 0.2 * (rand - 0.5)).to_i
        actual_delay = delay + jitter
        element.type(char)
        sleep(actual_delay / 1000.0) if actual_delay > 0
      end
    else
      element.type(text)
    end
    
    wait_for_network_idle
  end

  def select_option(css_selector, option_text)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element
    raise "Element is not a select: #{css_selector}" unless element.tag_name.downcase == "select"

    element.scroll_into_view
    sleep(0.2)
    
    element.select(option_text)
    wait_for_network_idle
  end

  def element_in_viewport?(css_selector)
    element = wait_for_element(css_selector)
    return false unless element

    script = <<~JAVASCRIPT
      (function() {
        const el = arguments[0];
        const rect = el.getBoundingClientRect();
        const viewportHeight = window.innerHeight;
        return rect.top >= 0 && rect.top < viewportHeight;
      })();
    JAVASCRIPT

    @browser.evaluate(script, element)
  end

  def scroll_to_element(css_selector)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.3)
  end

  def evaluate(script)
    @browser.evaluate(script)
  end

  def hover_element(css_selector)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.2)
    element.hover
    sleep(0.5)
  end

  def quit
    return unless @browser
    
    begin
      @browser.quit
      @browser = nil
    rescue => e
      Rails.logger.warn "BrowserService: Error during quit: #{e.message}"
      # Try to force close if normal quit fails
      begin
        @browser.close if @browser.respond_to?(:close)
      rescue => close_error
        Rails.logger.warn "BrowserService: Force close also failed: #{close_error.message}"
      end
      @browser = nil
    end
  end

  private

  def wait_for_network_idle(timeout: 5)
    @browser.network.wait_for_idle(timeout: timeout)
  rescue Ferrum::TimeoutError
    # Continue if network doesn't become idle within timeout
  end
end

