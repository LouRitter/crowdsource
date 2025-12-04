class DomDistiller
  def self.distill(browser)
    script = <<~JAVASCRIPT
      (function() {
        const elements = [];
        const seen = new Set();
        
        const isVisible = (el) => {
          const style = window.getComputedStyle(el);
          return style.display !== 'none' && 
                 style.visibility !== 'hidden' && 
                 style.opacity !== '0' &&
                 el.offsetWidth > 0 && 
                 el.offsetHeight > 0;
        };
        
        const getText = (el) => {
          return el.textContent.trim().replace(/\\s+/g, ' ').substring(0, 100);
        };
        
        const getSelector = (el) => {
          if (el.id) return `#${el.id}`;
          if (el.className && typeof el.className === 'string') {
            const classes = el.className.split(' ').filter(c => c).join('.');
            if (classes) return `${el.tagName.toLowerCase()}.${classes}`;
          }
          return el.tagName.toLowerCase();
        };
        
        const interactiveSelectors = [
          'button',
          'a[href]',
          'input[type="button"]',
          'input[type="submit"]',
          'input[type="checkbox"]',
          'input[type="radio"]',
          'select',
          '[role="button"]',
          '[role="link"]',
          '[onclick]',
          '[data-action]'
        ];
        
        interactiveSelectors.forEach(selector => {
          document.querySelectorAll(selector).forEach((el, index) => {
            if (!isVisible(el) || seen.has(el)) return;
            seen.add(el);
            
            const text = getText(el);
            const selector = getSelector(el);
            const tag = el.tagName.toLowerCase();
            const href = el.getAttribute('href') || null;
            const hrefAbsolute = el.href || null;
            const type = el.type || null;
            const role = el.getAttribute('role') || null;
            
            elements.push({
              id: `element_${elements.length}`,
              tag: tag,
              selector: selector,
              text: text,
              href: href,
              hrefAbsolute: hrefAbsolute,
              type: type,
              role: role
            });
          });
        });
        
        return elements.map(el => {
          const parts = [
            el.id,
            el.tag,
            el.selector,
            el.text ? `"${el.text}"` : '',
            el.href ? `href="${el.href}"` : '',
            el.hrefAbsolute ? `hrefAbsolute="${el.hrefAbsolute}"` : '',
            el.type ? `type="${el.type}"` : '',
            el.role ? `role="${el.role}"` : ''
          ].filter(p => p);
          return parts.join(' | ');
        });
      })();
    JAVASCRIPT

    browser.evaluate(script)
  end
end

