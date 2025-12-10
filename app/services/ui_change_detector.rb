class UIChangeDetector
  # Detects various types of UI changes after user interactions:
  # - Search results / autocomplete
  # - Form dropdowns / suggestions
  # - Modal dialogs
  # - Dynamic content loading
  # - Filter results
  # - etc.

  def self.detect_changes(browser, change_types: [:search_results, :autocomplete, :modal, :dropdown, :dynamic_content])
    browser_instance = browser.is_a?(BrowserService) ? browser.instance_variable_get(:@browser) : browser
    
    results = {
      changes_detected: false,
      change_type: nil,
      element_count: 0,
      sample_texts: [],
      element_ids: [],
      shadow_dom_detected: false
    }
    
    # Check for all requested change types
    change_types.each do |type|
      case type
      when :search_results, :autocomplete
        search_result = detect_search_results(browser_instance)
        if search_result[:found]
          results.merge!(
            changes_detected: true,
            change_type: type,
            element_count: search_result[:itemCount],
            sample_texts: search_result[:sampleTexts] || [],
            shadow_dom_detected: search_result[:selector]&.include?('Shadow DOM')
          )
          return results
        end
      when :modal
        modal_result = detect_modal(browser_instance)
        if modal_result[:found]
          results.merge!(
            changes_detected: true,
            change_type: :modal,
            element_count: modal_result[:elementCount] || 0,
            sample_texts: modal_result[:sampleTexts] || []
          )
          return results
        end
      when :dropdown
        dropdown_result = detect_dropdown(browser_instance)
        if dropdown_result[:found]
          results.merge!(
            changes_detected: true,
            change_type: :dropdown,
            element_count: dropdown_result[:itemCount] || 0,
            sample_texts: dropdown_result[:sampleTexts] || []
          )
          return results
        end
      when :dynamic_content
        dynamic_result = detect_dynamic_content(browser_instance)
        if dynamic_result[:found]
          results.merge!(
            changes_detected: true,
            change_type: :dynamic_content,
            element_count: dynamic_result[:newElementCount] || 0,
            sample_texts: dynamic_result[:sampleTexts] || []
          )
          return results
        end
      end
    end
    
    results
  end

  private

  def self.detect_search_results(browser)
    browser.evaluate(<<~JAVASCRIPT)
      (function() {
        // Function to traverse Shadow DOM recursively
        const getAllElementsInShadowRoot = (root) => {
          const elements = [];
          const walker = document.createTreeWalker(
            root,
            NodeFilter.SHOW_ELEMENT,
            null,
            false
          );
          
          let node;
          while (node = walker.nextNode()) {
            elements.push(node);
            if (node.shadowRoot) {
              elements.push(...getAllElementsInShadowRoot(node.shadowRoot));
            }
          }
          return elements;
        };
        
        // Check all elements including Shadow DOM
        const allElements = getAllElementsInShadowRoot(document);
        
        // First, check for MDN-specific search modal (mdn-search-modal)
        const mdnSearchModal = document.querySelector('mdn-search-modal');
        if (mdnSearchModal && mdnSearchModal.shadowRoot) {
          const modalInput = mdnSearchModal.shadowRoot.querySelector('input[type="search"], input[placeholder*="Search"], input');
          if (modalInput && document.activeElement === modalInput) {
            const modalResults = mdnSearchModal.shadowRoot.querySelectorAll('a, [role="option"], [role="menuitem"], li, .result, [class*="result"]');
            if (modalResults.length > 0) {
              return {
                found: true,
                selector: 'mdn-search-modal (Shadow DOM)',
                itemCount: modalResults.length,
                sampleTexts: Array.from(modalResults).slice(0, 8).map(i => {
                  const text = i.textContent.trim().substring(0, 80);
                  const href = i.getAttribute('href') || i.closest('a')?.getAttribute('href') || '';
                  return text || href;
                }).filter(t => t.length > 0)
              };
            }
          }
        }
        
        // Look for common search result containers
        const resultSelectors = [
          '[role="listbox"]', '[role="menu"]', '[class*="result"]', 
          '[class*="suggestion"]', '[class*="autocomplete"]', '[class*="dropdown"]',
          '[class*="search-result"]', 'ul[id*="search"]', 'div[id*="result"]',
          '.cdx-menu', '.cdx-typeahead-search__menu', '[class*="typeahead"]',
          '[class*="menu-item"]', '[class*="search-footer"]', '.cdx-menu-item'
        ];
        
        for (let selector of resultSelectors) {
          const results = document.querySelectorAll(selector);
          for (let result of results) {
            const rect = result.getBoundingClientRect();
            const style = window.getComputedStyle(result);
            if (rect.height > 30 && rect.width > 50 && style.display !== 'none' && style.visibility !== 'hidden') {
              const items = result.querySelectorAll('a, li, [role="option"], [role="menuitem"], .cdx-menu-item');
              if (items.length > 0) {
                return {
                  found: true,
                  selector: selector,
                  itemCount: items.length,
                  sampleTexts: Array.from(items).slice(0, 8).map(i => {
                    const text = i.textContent.trim().substring(0, 80);
                    const href = i.getAttribute('href') || i.closest('a')?.getAttribute('href') || '';
                    return text || href;
                  }).filter(t => t.length > 0)
                };
              }
            }
          }
          
          // Check Shadow DOM elements
          for (let el of allElements) {
            if (el.matches && el.matches(selector)) {
              const rect = el.getBoundingClientRect();
              const style = window.getComputedStyle(el);
              if (rect.height > 30 && rect.width > 50 && style.display !== 'none' && style.visibility !== 'hidden') {
                const items = Array.from(el.querySelectorAll('a, li, [role="option"], [role="menuitem"], .cdx-menu-item'));
                if (items.length > 0) {
                  return {
                    found: true,
                    selector: selector + ' (in Shadow DOM)',
                    itemCount: items.length,
                    sampleTexts: items.slice(0, 8).map(i => {
                      const text = i.textContent.trim().substring(0, 80);
                      const href = i.getAttribute('href') || i.closest('a')?.getAttribute('href') || '';
                      return text || href;
                    }).filter(t => t.length > 0)
                  };
                }
              }
            }
          }
        }
        
        // Also check for any visible clickable items that appeared after typing
        const visibleClickables = Array.from(document.querySelectorAll('a, [role="option"], [role="menuitem"], .cdx-menu-item')).filter(el => {
          const rect = el.getBoundingClientRect();
          const style = window.getComputedStyle(el);
          return rect.height > 20 && rect.width > 50 && 
                 style.display !== 'none' && style.visibility !== 'hidden' &&
                 (el.textContent.trim().length > 0 || el.getAttribute('href'));
        });
        
        if (visibleClickables.length > 0) {
          return {
            found: true,
            selector: 'visible clickable items',
            itemCount: visibleClickables.length,
            sampleTexts: visibleClickables.slice(0, 8).map(i => {
              const text = i.textContent.trim().substring(0, 80);
              const href = i.getAttribute('href') || '';
              return text || href;
            }).filter(t => t.length > 0)
          };
        }
        
        return { found: false };
      })();
    JAVASCRIPT
  end

  def self.detect_modal(browser)
    browser.evaluate(<<~JAVASCRIPT)
      (function() {
        const modals = document.querySelectorAll('dialog[open], [role="dialog"], .modal, [class*="modal"], [class*="overlay"], [class*="popup"]');
        for (let modal of modals) {
          const rect = modal.getBoundingClientRect();
          const style = window.getComputedStyle(modal);
          if (rect.width > 100 && rect.height > 100 && style.display !== 'none' && style.visibility !== 'hidden') {
            const interactiveElements = modal.querySelectorAll('button, a, input, select, textarea, [role="button"], [role="link"]');
            return {
              found: true,
              elementCount: interactiveElements.length,
              sampleTexts: Array.from(interactiveElements).slice(0, 5).map(el => el.textContent.trim().substring(0, 50)).filter(t => t.length > 0)
            };
          }
        }
        return { found: false };
      })();
    JAVASCRIPT
  end

  def self.detect_dropdown(browser)
    browser.evaluate(<<~JAVASCRIPT)
      (function() {
        const dropdowns = document.querySelectorAll('select, [role="listbox"], [class*="dropdown"], [class*="select"]');
        for (let dropdown of dropdowns) {
          const rect = dropdown.getBoundingClientRect();
          const style = window.getComputedStyle(dropdown);
          if (rect.height > 50 && style.display !== 'none' && style.visibility !== 'hidden') {
            const options = dropdown.querySelectorAll('option, [role="option"], li');
            if (options.length > 0) {
              return {
                found: true,
                itemCount: options.length,
                sampleTexts: Array.from(options).slice(0, 8).map(opt => opt.textContent.trim().substring(0, 50)).filter(t => t.length > 0)
              };
            }
          }
        }
        return { found: false };
      })();
    JAVASCRIPT
  end

  def self.detect_dynamic_content(browser)
    browser.evaluate(<<~JAVASCRIPT)
      (function() {
        // Look for elements that might have loaded dynamically (e.g., infinite scroll, lazy load)
        const dynamicContainers = document.querySelectorAll('[class*="lazy"], [class*="infinite"], [class*="load-more"], [data-loaded="true"]');
        let newElements = 0;
        const sampleTexts = [];
        
        for (let container of dynamicContainers) {
          const rect = container.getBoundingClientRect();
          const style = window.getComputedStyle(container);
          if (rect.height > 50 && style.display !== 'none') {
            const items = container.querySelectorAll('article, [class*="item"], [class*="card"], li');
            newElements += items.length;
            if (sampleTexts.length < 5) {
              Array.from(items).slice(0, 3).forEach(item => {
                const text = item.textContent.trim().substring(0, 50);
                if (text.length > 0) sampleTexts.push(text);
              });
            }
          }
        }
        
        if (newElements > 0) {
          return {
            found: true,
            newElementCount: newElements,
            sampleTexts: sampleTexts
          };
        }
        
        return { found: false };
      })();
    JAVASCRIPT
  end
end

