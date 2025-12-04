require "ferrum"

class BrowserService
  def initialize(headless: true, window_size: [1920, 1080])
    @browser = Ferrum::Browser.new(
      headless: headless,
      window_size: window_size,
      browser_options: {
        "no-sandbox" => nil,
        "disable-setuid-sandbox" => nil
      }
    )
  end

  def visit(url)
    @browser.goto(url)
    wait_for_network_idle
  end

  def screenshot_base64(full_page: false)
    @browser.screenshot(format: :png, full: full_page).base64
  end

  def current_url
    @browser.current_url
  end

  def click_element(css_selector)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.2)
    element.click
    wait_for_network_idle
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

  def type_text(css_selector, text)
    element = wait_for_element(css_selector)
    raise "Element not found: #{css_selector}" unless element

    element.scroll_into_view
    sleep(0.2)
    element.focus
    element.type(text)
    wait_for_network_idle
  end

  def quit
    @browser.quit
  end

  private

  def wait_for_network_idle(timeout: 5)
    @browser.network.wait_for_idle(timeout: timeout)
  rescue Ferrum::TimeoutError
    # Continue if network doesn't become idle within timeout
  end
end

