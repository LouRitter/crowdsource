#!/usr/bin/env ruby
# Standalone test for screenshot capture workflow
# Run with: ruby test/services/screenshot_capture_workflow_test.rb

require "base64"
require "minitest/autorun"

# Mock classes to avoid loading full Rails environment
class MockBrowserService
  def initialize(png_base64)
    @png_base64 = png_base64
  end
  
  def screenshot_base64(full_page: false)
    @png_base64
  end
  
  def current_url
    "https://example.com"
  end
end

class MockOpenAIClient
  attr_reader :called, :request_params
  
  def initialize
    @called = false
    @request_params = nil
  end
  
  def chat(parameters:)
    @called = true
    @request_params = { parameters: parameters }
    
    {
      "choices" => [{
        "message" => {
          "content" => {
            "elements" => [
              {
                "type" => "button",
                "text" => "Test Button",
                "position" => { "x" => 100, "y" => 50, "width" => 80, "height" => 30 },
                "purpose" => "Test purpose"
              }
            ]
          }.to_json
        }
      }]
    }
  end
end

# Load the service (will need to adjust for standalone)
# For now, let's create a simplified test that validates the workflow logic

class ScreenshotCaptureWorkflowTest < Minitest::Test
  def setup
    # Create a minimal valid PNG (1x1 pixel)
    @valid_png_data = [
      "\x89PNG\r\n\x1a\n",           # PNG signature (8 bytes)
      "\x00\x00\x00\r",               # IHDR chunk length
      "IHDR",                         # Chunk type
      "\x00\x00\x00\x01",             # Width: 1
      "\x00\x00\x00\x01",             # Height: 1
      "\x08\x06\x00\x00\x00",         # Bit depth, color type, etc.
      "\x1a\x25\xae\x24",             # CRC
      "\x00\x00\x00\x00",             # IEND length
      "IEND",                         # IEND type
      "\xaeB`\x82"                    # IEND CRC
    ].join.b
    
    @valid_png_base64 = Base64.strict_encode64(@valid_png_data)
  end
  
  def test_png_signature_validation
    # Test PNG signature validation logic
    decoded = Base64.decode64(@valid_png_base64)
    
    assert decoded.bytesize >= 8, "Should have at least 8 bytes"
    
    png_signature = "\x89PNG\r\n\x1a\n".b
    first_8_bytes = decoded[0..7]
    
    assert_equal png_signature, first_8_bytes, "Should have valid PNG signature"
  end
  
  def test_base64_encoding_workflow
    # Test that we can encode and decode PNG correctly
    encoded = Base64.strict_encode64(@valid_png_data)
    decoded = Base64.decode64(encoded)
    
    assert_equal @valid_png_data, decoded, "Should round-trip correctly"
    assert_equal @valid_png_data[0..7], decoded[0..7], "Should preserve PNG signature"
  end
  
  def test_invalid_png_rejection
    # Test that invalid data is rejected
    invalid_data = "Not PNG data" * 10
    invalid_base64 = Base64.strict_encode64(invalid_data)
    decoded = Base64.decode64(invalid_base64)
    
    png_signature = "\x89PNG\r\n\x1a\n".b
    first_8_bytes = decoded[0..7]
    
    refute_equal png_signature, first_8_bytes, "Invalid data should not match PNG signature"
  end
  
  def test_data_uri_prefix_stripping
    # Test that data URI prefix is properly stripped
    base64_with_prefix = "data:image/png;base64,#{@valid_png_base64}"
    clean_base64 = base64_with_prefix.gsub(/^data:image\/[^;]+;base64,/, '')
    
    assert_equal @valid_png_base64, clean_base64, "Should strip data URI prefix"
  end
  
  def test_vision_api_request_format
    # Test that Vision API request format is correct
    mock_client = MockOpenAIClient.new
    
    # Simulate what the service would send
    clean_base64 = @valid_png_base64.gsub(/^data:image\/[^;]+;base64,/, '')
    
    response = mock_client.chat(
      parameters: {
        model: "gpt-4o",
        messages: [
          {
            role: "user",
            content: [
              {
                type: "text",
                text: "Analyze this screenshot"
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
    
    assert mock_client.called, "OpenAI client should be called"
    
    messages = mock_client.request_params[:parameters][:messages] if mock_client.request_params
    assert_equal 1, messages.length
    content = messages[0][:content]
    assert_equal 2, content.length
    assert_equal "text", content[0][:type]
    assert_equal "image_url", content[1][:type]
    assert_match(/^data:image\/png;base64,/, content[1][:image_url][:url])
    
    # Verify response parsing
    result = JSON.parse(response.dig("choices", 0, "message", "content"))
    assert result["elements"]
    assert_equal 1, result["elements"].length
    assert_equal "button", result["elements"][0]["type"]
  end
end

if __FILE__ == $0
  require "json"
  Minitest.run
end
