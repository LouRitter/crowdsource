require "net/http"
require "uri"

module PatternHunter
  class ContentParser
    def initialize(url)
      @url = url
    end

    def parse
      content = fetch_content
      {
        url: @url,
        title: extract_title(content),
        body: extract_body(content),
        raw_html: content
      }
    rescue StandardError => e
      {
        url: @url,
        title: "Error fetching content",
        body: "Error: #{e.message}",
        raw_html: "",
        error: e.message
      }
    end

    private

    def fetch_content
      uri = URI.parse(@url)
      response = Net::HTTP.get_response(uri)
      
      if response.is_a?(Net::HTTPRedirection)
        location = response["location"]
        uri = URI.parse(location)
        response = Net::HTTP.get_response(uri)
      end

      raise "Failed to fetch content: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      response.body
    end

    def extract_title(html)
      title_match = html.match(/<title[^>]*>(.*?)<\/title>/im)
      return title_match[1].strip if title_match

      h1_match = html.match(/<h1[^>]*>(.*?)<\/h1>/im)
      return strip_html(h1_match[1]).strip if h1_match

      "Untitled"
    end

    def extract_body(html)
      body = html.dup
      
      body.gsub!(/<script[^>]*>.*?<\/script>/im, "")
      body.gsub!(/<style[^>]*>.*?<\/style>/im, "")
      body.gsub!(/<nav[^>]*>.*?<\/nav>/im, "")
      body.gsub!(/<header[^>]*>.*?<\/header>/im, "")
      body.gsub!(/<footer[^>]*>.*?<\/footer>/im, "")
      body.gsub!(/<aside[^>]*>.*?<\/aside>/im, "")
      
      main_content = body.match(/<main[^>]*>(.*?)<\/main>/im)
      body = main_content[1] if main_content
      
      article_content = body.match(/<article[^>]*>(.*?)<\/article>/im)
      body = article_content[1] if article_content
      
      text = strip_html(body)
      text.gsub(/\s+/, " ").strip
    end

    def strip_html(text)
      text.gsub(/<[^>]+>/, "")
          .gsub(/&nbsp;/, " ")
          .gsub(/&amp;/, "&")
          .gsub(/&lt;/, "<")
          .gsub(/&gt;/, ">")
          .gsub(/&quot;/, '"')
          .gsub(/&#39;/, "'")
    end
  end
end




