require "uri"
require "digest"

class DomDistiller
  def self.distill(browser, detect_patterns: true, use_interactive_discovery: true, use_visual_detection: false, use_cache: true)
    current_url = get_current_url(browser)
    cache_service = DiscoveryCacheService.new if use_cache
    
    # Check cache for discovered elements
    cached_elements = []
    if use_cache && current_url
      cached_elements = cache_service.get_cached_elements(current_url)
    end
    
    extraction_result = extract_elements(browser)
    
    # Handle new format that includes geometry_map
    if extraction_result.is_a?(Hash)
      raw_elements = extraction_result['elements'] || []
      geometry_map = extraction_result['geometry_map'] || {}
    else
      raw_elements = extraction_result || []
      geometry_map = {}
    end
    
    # Use interactive discovery to find hidden/nested elements
    discovered_elements = []
    
    # Use cached elements if available
    if cached_elements.any?
      Rails.logger.debug("Using #{cached_elements.length} cached discovered elements")
      discovered_elements = cached_elements
    elsif use_interactive_discovery
      begin
        discovery_service = ElementDiscoveryService.new(browser)
        
        # Get recommended strategies from cache
        domain = extract_domain_from_url(current_url) if current_url
        default_strategies = [:shadow_dom]
        
        if use_cache && domain
          recommended = cache_service.recommend_strategies(domain, default_strategies: default_strategies)
        else
          recommended = default_strategies
        end
        
        # Build strategy list
        strategies = recommended.dup
        
        # Add visual detection if enabled (more expensive, so optional)
        if use_visual_detection && !strategies.include?(:visual_detection)
          strategies << :visual_detection
        end
        
        # Track timing for strategy effectiveness
        start_time = Time.current
        discovered_elements = discovery_service.discover_elements(strategies: strategies)
        duration = Time.current - start_time
        
        # Cache discovered elements
        if use_cache && current_url && discovered_elements.any?
          cache_service.cache_discovered_elements(current_url, discovered_elements)
          
          # Record strategy effectiveness for each strategy used
          if domain
            strategies.each do |strategy|
              cache_service.record_strategy_effectiveness(
                domain,
                strategy.to_s,
                success: discovered_elements.any?,
                duration: duration
              )
            end
          end
        end
      rescue => e
        Rails.logger.warn("Interactive discovery failed: #{e.message}")
        
        # Record failure
        if use_cache && current_url && domain
          strategies.each do |strategy|
            cache_service.record_strategy_effectiveness(
              domain,
              strategy.to_s,
              success: false
            )
          end
        end
      end
    end
    
    # Merge discovered elements with initial scan
    if discovered_elements.any?
      raw_elements = merge_discovered_elements(raw_elements, discovered_elements)
    end
    
    annotated_elements = if detect_patterns
      annotate_with_patterns(raw_elements)
    else
      raw_elements
    end
    
    # Calculate content hash based on visible text of all elements
    # This helps track state changes (like modals opening) even if URL stays same
    visible_text = annotated_elements.map do |el|
      # Extract text content which is usually in quotes, e.g. "Search"
      match = el.match(/"([^"]*)"/)
      match ? match[1] : ""
    end.join
    
    content_hash = Digest::MD5.hexdigest(visible_text)
    
    # Return hash with both elements and geometry_map for coordinate clicking
    {
      'elements' => annotated_elements,
      'geometry_map' => geometry_map,
      'content_hash' => content_hash
    }
  end

  def self.get_current_url(browser)
    begin
      if browser.respond_to?(:current_url)
        browser.current_url
      elsif browser.respond_to?(:evaluate)
        browser.evaluate("window.location.href")
      else
        nil
      end
    rescue
      nil
    end
  end

  def self.extract_domain_from_url(url)
    return nil unless url
    URI.parse(url).host rescue nil
  end
  
  def self.merge_discovered_elements(existing_elements, discovered_elements)
    # Convert discovered elements to same format as existing elements
    discovered_formatted = discovered_elements.map do |el|
      format_discovered_element(el)
    end
    
    # Merge, avoiding duplicates
    all_elements = existing_elements + discovered_formatted
    all_elements.uniq { |e| e.split(' | ').first } # Unique by element ID
  end
  
  def self.format_discovered_element(el_data)
    # Format discovered element to match existing element format
    # Handle both symbol and string keys (from JavaScript return)
    el_hash = el_data.is_a?(Hash) ? el_data : {}
    selector = el_hash[:selector] || el_hash['selector'] || "#{el_hash[:tag] || el_hash['tag']}"
    text = el_hash[:text] || el_hash['text'] || el_hash[:title] || el_hash['title'] || el_hash[:'aria-label'] || el_hash['aria-label'] || ''
    tag = el_hash[:tag] || el_hash['tag'] || 'element'
    
    # Determine discovery method note
    detection_method = el_hash[:detection_method] || el_hash['detection_method']
    if el_hash[:inShadowDOM] || el_hash['inShadowDOM']
      hidden_note = '[Shadow DOM]'
    elsif detection_method == 'visual' || detection_method == 'ocr' || detection_method == 'vision_api'
      hidden_note = '[Visual Detection]'
    else
      hidden_note = '[Discovered]'
    end
    
    # Add visual note if present
    visual_note = el_hash[:visual_note] || el_hash['visual_note']
    hidden_note += " #{visual_note}" if visual_note
    
    # Generate a unique element ID
    element_id = "discovered_#{rand(100000)}"
    
    "#{element_id} | #{tag} | #{selector} | \"#{text}\" | #{hidden_note}"
  end

  def self.extract_elements(browser)
    browser.network.wait_for_idle(timeout: 5) rescue nil
    sleep(2.0)  # Give more time for lazy-loaded elements
    
    script = <<~JAVASCRIPT
      (function() {
        const elements = [];
        const seen = new Set();
        const viewportHeight = window.innerHeight;
        const viewportWidth = window.innerWidth;
        const debugLog = [];
        
        const isVisible = (el) => {
          const style = window.getComputedStyle(el);
          const tag = el.tagName.toLowerCase();
          
          if (tag === 'input' || tag === 'textarea' || tag === 'select') {
            return style.display !== 'none';
          }
          
          if (tag === 'button') {
            return style.display !== 'none' && style.visibility !== 'hidden';
          }
          
          return style.display !== 'none' && 
                 style.visibility !== 'hidden' && 
                 style.opacity !== '0' &&
                 el.offsetWidth > 0 && 
                 el.offsetHeight > 0;
        };
        
        const isClickable = (el) => {
          const style = window.getComputedStyle(el);
          const tag = el.tagName.toLowerCase();
          const interactiveTags = ['button', 'a', 'input', 'select', 'textarea'];
          const hasClickableRole = ['button', 'link', 'tab', 'menuitem'].includes(el.getAttribute('role'));
          const hasClickHandler = el.onclick || el.hasAttribute('onclick') || el.hasAttribute('data-action');
          const hasPointerCursor = style.cursor === 'pointer';
          
          return interactiveTags.includes(tag) || hasClickableRole || hasClickHandler || hasPointerCursor;
        };
        
        const isAccessibilitySkipLink = (el) => {
          if (el.tagName.toLowerCase() !== 'a') return false;
          const href = el.getAttribute('href') || '';
          const text = el.textContent.toLowerCase();
          return href.startsWith('#') && (text.includes('skip') || text.includes('jump'));
        };
        
        const getElementCharacteristics = (el) => {
          const tag = el.tagName.toLowerCase();
          const rect = el.getBoundingClientRect();
          const area = rect.width * rect.height;
          
          const characteristics = {
            isLargeElement: area > 5000,
            isInteractiveInput: ['input', 'textarea', 'select'].includes(tag),
            isActionButton: tag === 'button' || (tag === 'a' && el.getAttribute('href')),
            hasSubmitBehavior: tag === 'button' && (el.type === 'submit' || el.closest('form') !== null),
            isInForm: el.closest('form') !== null,
            nearbyElements: []
          };
          
          return characteristics;
        };
        
        const getText = (el) => {
          const text = el.textContent.trim().replace(/\\s+/g, ' ').substring(0, 100);
          if (!text || text.length < 3) {
            const title = el.getAttribute('title');
            if (title) return title;
            const ariaLabel = el.getAttribute('aria-label');
            if (ariaLabel) return ariaLabel;
          }
          return text;
        };
        
        const getSelector = (el) => {
          if (el.id) return `#${el.id}`;
          if (el.className && typeof el.className === 'string') {
            const classes = el.className.split(' ').filter(c => c).join('.');
            if (classes) return `${el.tagName.toLowerCase()}.${classes}`;
          }
          return el.tagName.toLowerCase();
        };
        
        const getAccessibilityName = (el) => {
          return el.getAttribute('aria-label') || 
                 el.getAttribute('aria-labelledby') || 
                 el.getAttribute('title') || 
                 null;
        };
        
        const getSemanticParent = (el) => {
          const semanticTags = ['header', 'nav', 'footer', 'main', 'aside', 'form', 'section'];
          let current = el.parentElement;
          
          while (current && current !== document.body) {
            const tag = current.tagName.toLowerCase();
            const role = current.getAttribute('role');
            
            if (semanticTags.includes(tag) || role === 'dialog' || role === 'navigation' || role === 'banner' || role === 'contentinfo') {
              let sectionName = current.getAttribute('aria-label');
              
              if (!sectionName) {
                const heading = current.querySelector('h1, h2, h3, h4, h5, h6');
                if (heading) {
                  sectionName = heading.textContent.trim().substring(0, 50);
                }
              }
              
              if (!sectionName) {
                sectionName = tag.charAt(0).toUpperCase() + tag.slice(1);
              }
              
              return `${tag}:${sectionName}`;
            }
            
            current = current.parentElement;
          }
          
          return 'body:Main Content';
        };
        
        const calculateVisualProminence = (el) => {
          const rect = el.getBoundingClientRect();
          const area = rect.width * rect.height;
          
          const centerX = rect.left + rect.width / 2;
          const centerY = rect.top + rect.height / 2;
          const viewportCenterX = viewportWidth / 2;
          const viewportCenterY = viewportHeight / 2;
          
          const distanceFromCenter = Math.sqrt(
            Math.pow(centerX - viewportCenterX, 2) + 
            Math.pow(centerY - viewportCenterY, 2)
          );
          const maxDistance = Math.sqrt(
            Math.pow(viewportWidth / 2, 2) + 
            Math.pow(viewportHeight / 2, 2)
          );
          const centeredness = 1 - (distanceFromCenter / maxDistance);
          
          return Math.round(area * (1 + centeredness));
        };
        
        const getPositioning = (el) => {
          const style = window.getComputedStyle(el);
          const position = style.position;
          
          if (position === 'fixed' || position === 'sticky') {
            return position;
          }
          return 'static';
        };
        
        // COMPREHENSIVE DEBUG: Check what buttons actually exist
        const allButtons = Array.from(document.querySelectorAll('button'));
        const allRoleButtons = Array.from(document.querySelectorAll('[role="button"]'));
        const allClickableWithSearch = Array.from(document.querySelectorAll('*')).filter(el => {
          const classStr = typeof el.className === 'string' ? el.className : (el.className.baseVal || '');
          const classes = classStr.toLowerCase();
          const role = (el.getAttribute('role') || '').toLowerCase();
          return (classes.includes('search') || role === 'searchbox') && 
                 (el.tagName === 'BUTTON' || el.tagName === 'DIV' || el.tagName === 'SPAN' || role === 'button');
        });
        
        // SPECIFIC SEARCH: Look for the MDN search button directly (including Shadow DOM)
        let mdnSearchButton = document.querySelector('button.mdn-search-button');
        // Also check Shadow DOM of custom elements
        if (!mdnSearchButton) {
          const customSearchElements = document.querySelectorAll('mdn-search-button, mdn-homepage-search');
          for (let customEl of customSearchElements) {
            if (customEl.shadowRoot) {
              const shadowButton = customEl.shadowRoot.querySelector('button.mdn-search-button, button[title*="Search"], button[data-glean-id*="search"]');
              if (shadowButton) {
                mdnSearchButton = shadowButton;
                break;
              }
            }
          }
        }
        
        const searchByTitle = Array.from(document.querySelectorAll('[title*="Search"], [title*="search"]'));
        const searchByClass = Array.from(document.querySelectorAll('.mdn-search-button, [class*="search-button"]'));
        const searchByDataId = Array.from(document.querySelectorAll('[data-glean-id*="search"], [data-glean-id*="Search"], [data-glean-id*="quick-search"]'));
        
        debugLog.push({
          type: 'button-debug',
          'button-tags': allButtons.length,
          'role-buttons': allRoleButtons.length,
          'search-clickables': allClickableWithSearch.length,
          'mdn-search-button-found': !!mdnSearchButton,
          'mdn-search-button-details': mdnSearchButton ? {
            tag: mdnSearchButton.tagName,
            class: mdnSearchButton.className,
            title: mdnSearchButton.getAttribute('title'),
            text: mdnSearchButton.textContent.trim().substring(0, 30),
            isVisible: isVisible(mdnSearchButton),
            display: window.getComputedStyle(mdnSearchButton).display,
            visibility: window.getComputedStyle(mdnSearchButton).visibility,
            opacity: window.getComputedStyle(mdnSearchButton).opacity,
            width: mdnSearchButton.offsetWidth,
            height: mdnSearchButton.offsetHeight
          } : null,
          'search-by-title-count': searchByTitle.length,
          'search-by-title-samples': searchByTitle.slice(0, 5).map(el => ({
            tag: el.tagName,
            class: el.className,
            title: el.getAttribute('title')
          })),
          'search-by-class-count': searchByClass.length,
          'search-by-class-samples': searchByClass.slice(0, 5).map(el => ({
            tag: el.tagName,
            class: el.className,
            title: el.getAttribute('title')
          })),
          'search-by-data-id-count': searchByDataId.length,
          'search-by-data-id-samples': searchByDataId.slice(0, 5).map(el => ({
            tag: el.tagName,
            class: el.className,
            'data-glean-id': el.getAttribute('data-glean-id'),
            title: el.getAttribute('title')
          })),
          'button-samples': allButtons.slice(0, 15).map(b => ({
            tag: b.tagName,
            class: b.className,
            title: b.getAttribute('title'),
            text: b.textContent.trim().substring(0, 30)
          })),
          'search-clickable-samples': allClickableWithSearch.slice(0, 5).map(el => {
            const classStr = typeof el.className === 'string' ? el.className : (el.className.baseVal || '');
            return {
              tag: el.tagName,
              class: classStr,
              role: el.getAttribute('role'),
              title: el.getAttribute('title'),
              text: el.textContent.trim().substring(0, 30)
            };
          })
        });
        
        // Include search containers as interactive elements so they can be clicked
        const allCandidates = document.querySelectorAll(`
          input, 
          textarea, 
          select, 
          button, 
          a[href], 
          [role="button"], 
          [role="link"],
          [role="tab"],
          [role="menuitem"],
          [role="search"],
          [role="searchbox"],
          [role="combobox"],
          [onclick],
          [data-action],
          [contenteditable="true"],
          [class*="search"]:not([class*="result"]),
          [id*="search"]:not([id*="result"])
        `);
        
        // Debug: Log all buttons found
        const buttonsFromCandidates = Array.from(allCandidates).filter(el => el.tagName === 'BUTTON');
        const searchRelatedButtons = buttonsFromCandidates.filter(btn => {
          const cls = (btn.getAttribute('class') || '').toLowerCase();
          const title = (btn.getAttribute('title') || '').toLowerCase();
          const text = (btn.textContent || '').trim().toLowerCase();
          return cls.includes('search') || title.includes('search') || text.includes('search');
        });
        
        debugLog.push({
          type: 'initial-button-scan',
          totalButtons: buttonsFromCandidates.length,
          searchButtons: searchRelatedButtons.length,
          searchButtonDetails: searchRelatedButtons.map(btn => ({
            class: btn.getAttribute('class'),
            title: btn.getAttribute('title'),
            text: (btn.textContent || '').trim().substring(0, 30),
            isVisible: isVisible(btn)
          }))
        });
        
        debugLog.push({
          type: 'queryselector-results',
          count: allCandidates.length
        });
        
        // Debug: check for search button specifically
        const searchButtons = Array.from(allCandidates).filter(el => {
          const classes = (el.className || '').toLowerCase();
          const title = (el.getAttribute('title') || '').toLowerCase();
          const text = el.textContent.trim().toLowerCase();
          return classes.includes('search') || title.includes('search') || text.includes('search');
        });
        
        debugLog.push({
          type: 'search-candidates-found',
          count: searchButtons.length,
          details: searchButtons.map(btn => ({
            tag: btn.tagName,
            class: btn.className,
            title: btn.getAttribute('title'),
            text: btn.textContent.trim().substring(0, 30),
            passedVisibility: isVisible(btn)
          }))
        });
        
        // Convert to array and find clickable children inside search containers
        const candidatesArray = Array.from(allCandidates);
        const searchContainerChildren = [];
        
        candidatesArray.forEach(el => {
          const classStr = typeof el.className === 'string' ? el.className : (el.className.baseVal || '');
          const hasSearchClass = classStr.toLowerCase().includes('search') && !classStr.toLowerCase().includes('result');
          if (hasSearchClass && (el.tagName === 'DIV' || el.tagName === 'SPAN')) {
            // Find all buttons, links, and clickable elements inside this container
            const innerButtons = el.querySelectorAll('button, [role="button"], a[href], [onclick], [data-action]');
            innerButtons.forEach(btn => {
              if (!candidatesArray.includes(btn) && !searchContainerChildren.includes(btn)) {
                searchContainerChildren.push(btn);
              }
            });
          }
        });
        
        // Combine all candidates with search container children
        const allCandidatesCombined = candidatesArray.concat(searchContainerChildren);
        
        allCandidatesCombined.forEach((el, index) => {
          if (seen.has(el)) return;
          
          const classStr = typeof el.className === 'string' ? el.className : (el.className.baseVal || '');
          const hasSearchClass = classStr.toLowerCase().includes('search') && !classStr.toLowerCase().includes('result');
          const isSearchContainer = hasSearchClass && (el.tagName === 'DIV' || el.tagName === 'SPAN' || el.tagName === 'BUTTON');
          
          // Check if button is search-related (might be hidden but important)
          const isSearchButton = el.tagName === 'BUTTON' && (
            hasSearchClass ||
            (el.getAttribute('title') || '').toLowerCase().includes('search') ||
            (el.getAttribute('data-glean-id') || '').toLowerCase().includes('search') ||
            (el.getAttribute('aria-label') || '').toLowerCase().includes('search')
          );
          
          // Log ALL buttons that are being filtered out
          if (el.tagName === 'BUTTON' && !isVisible(el) && !isSearchButton) {
            debugLog.push({
              type: 'button-filtered-visibility',
              class: el.getAttribute('class') || '',
              title: el.getAttribute('title') || '',
              text: (el.textContent || '').trim().substring(0, 50)
            });
            return;
          }
          
          // Special case: Search containers and search buttons should always be captured even if hidden
          if (!isVisible(el) && !isSearchContainer && !isSearchButton) return;
          if (isAccessibilitySkipLink(el)) return;
          seen.add(el);
            
            const rect = el.getBoundingClientRect();
            const positionY = rect.top + window.scrollY;
            const aboveFold = rect.top >= 0 && rect.top < viewportHeight;
            
            let text = getText(el);
            const selectorStr = getSelector(el);
            const tag = el.tagName.toLowerCase();
            
            // If search container has no text, add descriptive label
            if (!text || text.trim() === '') {
              if (classStr.toLowerCase().includes('search') && !classStr.toLowerCase().includes('result')) {
                text = 'Search container (click to reveal search)';
              }
            }
            const href = el.getAttribute('href') || null;
            const hrefAbsolute = el.href || null;
            const type = el.type || null;
            const role = el.getAttribute('role') || null;
            const placeholder = el.getAttribute('placeholder') || null;
            const value = el.value || null;
            const name = el.getAttribute('name') || null;
            const required = el.hasAttribute('required');
            const ariaLabel = el.getAttribute('aria-label') || null;
            const ariaExpanded = el.getAttribute('aria-expanded') || null;
            const ariaHidden = el.getAttribute('aria-hidden') || null;
            const accessibilityName = getAccessibilityName(el);
            let clickable = isClickable(el);
            const classNames = el.className || '';
            
            // Search containers should always be clickable
            if (classStr.toLowerCase().includes('search') && !classStr.toLowerCase().includes('result')) {
              clickable = true;
            }
            const title = el.getAttribute('title') || null;
            const dataAttrs = Array.from(el.attributes)
              .filter(attr => attr.name.startsWith('data-'))
              .map(attr => `${attr.name}="${attr.value}"`)
              .join(' ');
            const id = el.id || null;
            const semanticParent = getSemanticParent(el);
            let visualProminence = calculateVisualProminence(el);
            const positioning = getPositioning(el);
            
            const area = rect.width * rect.height;
            if (area > 5000) {
              visualProminence = visualProminence * 1.5;
            }
            
            const hasNearbyInput = tag === 'button' && 
              Array.from(document.querySelectorAll('input, textarea')).some(input => {
                const inputRect = input.getBoundingClientRect();
                return Math.abs(inputRect.top - rect.top) < 50 && 
                       Math.abs(inputRect.left - rect.left) < 200;
              });
            
            let label = null;
            if (el.id) {
              const labelEl = document.querySelector(`label[for="${el.id}"]`);
              if (labelEl) label = labelEl.textContent.trim();
            }
            if (!label && el.labels && el.labels.length > 0) {
              label = el.labels[0].textContent.trim();
            }
            if (!label && el.parentElement && el.parentElement.tagName.toLowerCase() === 'label') {
              label = el.parentElement.textContent.trim();
            }
            
            let options = null;
            if (tag === 'select') {
              const optionElements = Array.from(el.querySelectorAll('option'));
              options = optionElements
                .filter(opt => opt.value || opt.textContent.trim())
                .map(opt => ({
                  value: opt.value || opt.textContent.trim(),
                  text: opt.textContent.trim()
                }));
            }
            
            elements.push({
              id: `element_${elements.length}`,
              tag: tag,
              selector: selectorStr,
              text: text,
              href: href,
              hrefAbsolute: hrefAbsolute,
              type: type,
              role: role,
              placeholder: placeholder,
              name: name,
              label: label,
              required: required,
              options: options,
              ariaLabel: ariaLabel,
              ariaExpanded: ariaExpanded,
              ariaHidden: ariaHidden,
              accessibilityName: accessibilityName,
              isClickable: clickable,
              positionY: positionY,
              aboveFold: aboveFold,
              semanticParent: semanticParent,
              visualProminence: visualProminence,
              positioning: positioning,
              hasNearbyInput: hasNearbyInput,
              elementSize: area > 5000 ? 'large' : (area > 1000 ? 'medium' : 'small'),
              className: classNames,
              title: title,
              dataAttrs: dataAttrs,
              elementId: id,
              // Full geometry for coordinate-based clicking
              geometry: {
                x: Math.round(rect.left),
                y: Math.round(rect.top),
                width: Math.round(rect.width),
                height: Math.round(rect.height),
                centerX: Math.round(rect.left + rect.width / 2),
                centerY: Math.round(rect.top + rect.height / 2)
              }
            });
        });
        
        // Debug: Check which buttons made it through all filters
        const finalButtons = elements.filter(el => el.tag === 'button');
        const finalSearchButtons = finalButtons.filter(btn => {
          const combined = `${btn.text || ''} ${btn.className || ''} ${btn.title || ''}`.toLowerCase();
          return combined.includes('search');
        });
        
        debugLog.push({
          type: 'final-button-count',
          totalElements: elements.length,
          totalButtons: finalButtons.length,
          searchButtons: finalSearchButtons.length,
          searchButtonDetails: finalSearchButtons.map(btn => ({
            id: btn.id,
            class: btn.className,
            title: btn.title,
            text: btn.text
          })),
          allButtonSamples: finalButtons.slice(0, 5).map(btn => ({
            id: btn.id,
            class: btn.className,
            title: btn.title,
            text: btn.text
          }))
        });
        
        const elementStrings = elements.map(el => {
          const semanticHints = [];
          const lowerText = (el.text || '').toLowerCase();
          const lowerClass = (el.className || '').toLowerCase();
          const lowerTitle = (el.title || '').toLowerCase();
          const lowerAria = (el.ariaLabel || '').toLowerCase();
          const combined = `${lowerText} ${lowerClass} ${lowerTitle} ${lowerAria}`;
          
          if (combined.includes('search') || combined.includes('find')) {
            semanticHints.push('search');
            // Search containers (DIVs/SPANs) are clickable - clicking them reveals the search input
            if (el.tag === 'div' || el.tag === 'span') {
              semanticHints.push('clickable-container');
            }
          }
          if (combined.includes('menu') || combined.includes('nav')) semanticHints.push('menu');
          if (combined.includes('submit') || combined.includes('send')) semanticHints.push('submit');
          if (combined.includes('login') || combined.includes('sign-in') || combined.includes('signin')) semanticHints.push('login');
          if (combined.includes('cart') || combined.includes('basket')) semanticHints.push('cart');
          if (combined.includes('filter') || combined.includes('sort')) semanticHints.push('filter');
          if (combined.includes('close') || combined.includes('dismiss')) semanticHints.push('close');
          if (combined.includes('open') || combined.includes('expand')) semanticHints.push('expand');
          if (combined.includes('dropdown') || combined.includes('select')) semanticHints.push('dropdown');
          
          const parts = [
            el.id,
            el.tag,
            el.selector,
            el.text ? `"${el.text}"` : '',
            semanticHints.length > 0 ? `[${semanticHints.join(', ')}]` : '',
            el.className ? `class="${el.className.substring(0, 50)}"` : '',
            el.title ? `title="${el.title}"` : '',
            el.href ? `href="${el.href}"` : '',
            el.hrefAbsolute ? `hrefAbsolute="${el.hrefAbsolute}"` : '',
            el.type ? `type="${el.type}"` : '',
            el.role ? `role="${el.role}"` : '',
            el.label ? `label="${el.label}"` : '',
            el.placeholder ? `placeholder="${el.placeholder}"` : '',
            el.name ? `name="${el.name}"` : '',
            el.required ? 'required' : '',
            el.options ? `options=[${el.options.map(o => `"${o.text}"`).join(', ')}]` : '',
            el.ariaLabel ? `aria-label="${el.ariaLabel}"` : '',
            el.ariaExpanded === 'false' ? 'expandable' : '',
            el.ariaExpanded === 'true' ? 'expanded' : '',
            el.ariaHidden ? `aria-hidden="${el.ariaHidden}"` : '',
            el.accessibilityName ? `accessibility-name="${el.accessibilityName}"` : '',
            el.isClickable ? 'clickable' : '',
            `position-y="${el.positionY}"`,
            el.aboveFold ? 'above-fold' : 'below-fold',
            `semantic-parent="${el.semanticParent}"`,
            `visual-prominence="${el.visualProminence}"`,
            `positioning="${el.positioning}"`,
            `element-size="${el.elementSize}"`,
            el.hasNearbyInput ? 'near-input' : '',
            // Include geometry in element string for coordinate fallback
            el.geometry ? `geometry="${el.geometry.x},${el.geometry.y},${el.geometry.width},${el.geometry.height}"` : ''
          ].filter(p => p);
          return parts.join(' | ');
        });
        
        // Build geometry map for coordinate-based clicking
        const geometryMap = {};
        elements.forEach(el => {
          if (el.geometry) {
            geometryMap[el.id] = {
              x: el.geometry.x,
              y: el.geometry.y,
              width: el.geometry.width,
              height: el.geometry.height,
              centerX: el.geometry.centerX,
              centerY: el.geometry.centerY,
              selector: el.selector
            };
          }
        });
        
        // Return elements, debug log, and geometry map
        return { elements: elementStrings, debug: debugLog, geometry_map: geometryMap };
      })();
    JAVASCRIPT

    result = browser.evaluate(script)
    
    # Log debug info and return full result including geometry_map
    if result.is_a?(Hash)
      Rails.logger.info "[DOM Distiller Debug] #{result['debug'].inspect}" if result['debug']&.any?
      # Return hash with both elements and geometry_map for coordinate clicking
      {
        'elements' => result['elements'] || [],
        'geometry_map' => result['geometry_map'] || {}
      }
    else
      { 'elements' => result || [], 'geometry_map' => {} }
    end
  end

  def self.annotate_with_patterns(element_strings)
    patterns = UiPattern.all.to_a
    return element_strings if patterns.empty?

    parsed_elements = parse_element_strings(element_strings)
    
    element_strings.map.with_index do |element_string, index|
      element_data = parsed_elements[index]
      next element_string unless element_data

      matched_pattern = find_matching_pattern(element_data, patterns)
      
      if matched_pattern
        "#{element_string} | [Pattern: #{matched_pattern[:name]}, Confidence: #{matched_pattern[:confidence]}]"
      else
        element_string
      end
    end
  end

  def self.parse_element_strings(element_strings)
    element_strings.map do |element_string|
      parts = element_string.split(" | ")
      next nil if parts.empty?

      element_id = parts[0]
      tag = parts[1] if parts.length > 1
      selector = parts[2] if parts.length > 2
      text_part = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
      role_part = parts.find { |p| p.start_with?("role=") }
      aria_label_part = parts.find { |p| p.start_with?("aria-label=") }

      text = text_part&.gsub(/^"/, "")&.gsub(/"$/, "") || ""
      role = role_part&.gsub(/^role="/, "")&.gsub(/"$/, "")
      aria_label = aria_label_part&.gsub(/^aria-label="/, "")&.gsub(/"$/, "")

      classes = if selector && selector.include?(".")
        selector.split(".")[1..]&.join(" ")&.split(" ") || []
      else
        []
      end

      {
        id: element_id,
        tag: tag,
        selector: selector,
        text: text,
        role: role,
        aria_label: aria_label,
        classes: classes
      }
    end
  end

  def self.find_matching_pattern(element_data, patterns)
    best_match = nil
    best_score = 0

    patterns.each do |pattern|
      score = calculate_match_score(element_data, pattern)
      
      if score > best_score && score >= 0.3
        best_match = {
          name: pattern.name,
          confidence: score >= 0.7 ? "High" : (score >= 0.5 ? "Medium" : "Low"),
          pattern: pattern
        }
        best_score = score
      end
    end

    best_match
  end

  def self.calculate_match_score(element_data, pattern)
    score = 0.0
    checks = 0

    if pattern.tags.present?
      checks += 1
      score += 1.0 if pattern.tags.include?(element_data[:tag])
    end

    if pattern.roles.present?
      checks += 1
      score += 1.0 if pattern.roles.include?(element_data[:role])
    end

    if pattern.classes.present?
      checks += 1
      class_matches = pattern.classes.any? { |pc| element_data[:classes].any? { |ec| ec.include?(pc) || pc.include?(ec) } }
      score += 1.0 if class_matches
    end

    explicit_cues = pattern.explicit_cues
    if explicit_cues.present?
      checks += 1
      text_match = explicit_cues.any? { |cue| element_data[:text]&.downcase&.include?(cue.downcase) }
      label_match = explicit_cues.any? { |cue| element_data[:aria_label]&.downcase&.include?(cue.downcase) }
      score += 1.0 if text_match || label_match
    end

    implicit_cues = pattern.implicit_cues
    if implicit_cues.present?
      checks += 1
      text_match = implicit_cues.any? { |cue| element_data[:text]&.include?(cue) }
      class_match = implicit_cues.any? { |cue| element_data[:classes].any? { |ec| ec.include?(cue) } }
      score += 1.0 if text_match || class_match
    end

    return 0.0 if checks.zero?
    score / checks
  end

  def self.get_pattern_for_element(element_string)
    parsed = parse_element_strings([element_string]).first
    return nil unless parsed

    patterns = UiPattern.all.to_a
    match = find_matching_pattern(parsed, patterns)
    match&.dig(:pattern)
  end

  def self.format_for_agent(element_strings, tech_literacy: 5)
    return [] if element_strings.empty?

    grouped = {}
    section_positions = {}
    
    element_strings.each do |element_string|
      parts = element_string.split(" | ")
      next if parts.empty?

      element_id = parts[0]
      tag = parts[1] if parts.length > 1
      
      # Extract position-y for sorting sections
      position_y_part = parts.find { |p| p.start_with?("position-y=") }
      position_y = if position_y_part
        position_y_part.gsub(/^position-y="/, "").gsub(/"$/, "").to_f
      else
        99999.0
      end
      
      semantic_parent_part = parts.find { |p| p.start_with?("semantic-parent=") }
      semantic_parent = if semantic_parent_part
        semantic_parent_part.gsub(/^semantic-parent="/, "").gsub(/"$/, "")
      else
        "body:Main Content"
      end

      grouped[semantic_parent] ||= []
      # Track the minimum position for each section
      section_positions[semantic_parent] = [section_positions[semantic_parent] || 99999, position_y].min
      
      text_part = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
      label_part = parts.find { |p| p.start_with?("label=") }
      placeholder_part = parts.find { |p| p.start_with?("placeholder=") }
      type_part = parts.find { |p| p.start_with?("type=") }
      options_part = parts.find { |p| p.start_with?("options=") }
      pattern_part = parts.find { |p| p.start_with?("[Pattern:") }
      above_fold = parts.any? { |p| p == "above-fold" }
      positioning_part = parts.find { |p| p.start_with?("positioning=") }
      size_part = parts.find { |p| p.start_with?("element-size=") }
      near_input = parts.any? { |p| p == "near-input" }
      ocr_detected = parts.any? { |p| p == "[OCR Detected]" }
      visual_detected = parts.any? { |p| p == "[Visual Detection]" }

      text = text_part&.gsub(/^"/, "")&.gsub(/"$/, "") || ""
      label = label_part&.gsub(/^label="/, "")&.gsub(/"$/, "")
      placeholder = placeholder_part&.gsub(/^placeholder="/, "")&.gsub(/"$/, "")
      positioning = positioning_part&.gsub(/^positioning="/, "")&.gsub(/"$/, "") || "static"
      size = size_part&.gsub(/^element-size="/, "")&.gsub(/"$/, "") || "small"

      display_text = label || text || placeholder || ""
      
      attributes = []
      attributes << "\"#{display_text}\"" unless display_text.empty?
      attributes << type_part if type_part
      attributes << options_part if options_part
      
      if pattern_part
        if tech_literacy >= 8
          attributes << pattern_part
        elsif tech_literacy < 3
          pattern_name = pattern_part.match(/\[Pattern: ([^,]+)/)[1] rescue nil
          attributes << "[Detected: #{pattern_name}]" if pattern_name
        end
      end
      
      attributes << "prominent" if size == "large"
      attributes << "near-input" if near_input
      attributes << "sticky/fixed" if positioning == "fixed" || positioning == "sticky"
      attributes << (above_fold ? "visible" : "requires-scroll")
      
      if ocr_detected
        attributes << "[OCR Detected - coordinates only, clicking may be imprecise]"
      elsif visual_detected
        attributes << "[Visual - coordinates only, clicking may be imprecise]"
      end

      line = "- #{element_id}: #{tag} #{attributes.join(' | ')}"
      grouped[semantic_parent] << line
    end
    
    formatted = []
    # Sort sections by their minimum position-y (top to bottom)
    sorted_sections = grouped.keys.sort_by { |key| section_positions[key] || 99999 }
    sorted_sections.each do |section_key|
      section_tag, section_name = section_key.split(":", 2)
      formatted << "[#{section_tag.capitalize}: #{section_name}]"
      formatted.concat(grouped[section_key])
      formatted << ""
    end

    formatted[0..-2]
  end
end

