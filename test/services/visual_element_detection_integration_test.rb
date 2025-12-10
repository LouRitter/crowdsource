#!/usr/bin/env ruby
# Integration test for VisualElementDetectionService screenshot workflow
# Tests the entire capture -> encode -> validate -> OCR -> Vision API flow
# Run with: ruby test/services/visual_element_detection_integration_test.rb

require_relative "../test_helper"
require "base64"

class VisualElementDetectionIntegrationTest < ActiveSupport::TestCase
  def setup
    # Create a minimal valid PNG image (1x1 pixel)
    @valid_png_data = [
      "\x89PNG\r\n\x1a\n",           # PNG signature (8 bytes)
      "\x00\x00\x00\r",               # IHDR chunk length (13 bytes)
      "IHDR",                         # Chunk type
      "\x00\x00\x00\x01",             # Width: 1
      "\x00\x00\x00\x01",             # Height: 1
      "\x08\x06\x00\x00\x00",         # Bit depth: 8, Color type: 6 (RGBA)
      "\x1a\x25\xae\x24",             # CRC for IHDR
      "\x00\x00\x00\x00",             # IDAT chunk length
      "IDAT",                         # Chunk type
      "\x08\x99\xe2\x27",             # CRC for IDAT
      "\x00\x00\x00\x00",             # IEND chunk length
      "IEND",                         # Chunk type
      "\xaeB`\x82"                    # IEND CRC
    ].join.b
    
    @valid_png_base64 = Base64.strict_encode64(@valid_png_data)
    
    # Mock browser service
    @mock_browser_service = Minitest::Mock.new
  end
  
  def test_complete_screenshot_workflow_one_step
    # This test simulates one complete step of the visual detection workflow:
    # 1. Capture screenshot
    # 2. Validate PNG
    # 3. Process with Vision API
    # 4. Return elements
    
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Step 1: Mock screenshot capture
    @mock_browser_service.expect(:screenshot_base64, @valid_png_base64, [{ full_page: false }])
    @mock_browser_service.expect(:current_url, "https://example.com", [])
    
    # Step 2: Mock OpenAI client for Vision API
    mock_client = Minitest::Mock.new
    mock_response = {
      "choices" => [{
        "message" => {
          "content" => {
            "elements" => [
              {
                "type" => "button",
                "text" => "Submit",
                "position" => { "x" => 100, "y" => 200, "width" => 100, "height" => 40 },
                "purpose" => "Submit the form"
              },
              {
                "type" => "input",
                "text" => "Email",
                "position" => { "x" => 50, "y" => 100, "width" => 200, "height" => 30 },
                "purpose" => "Enter email address"
              }
            ]
          }.to_json
        }
      }]
    }
    
    # Verify request format
    called = false
    mock_client.expect(:chat, mock_response) do |params|
      called = true
      
      # Validate request structure
      assert params.is_a?(Hash)
      assert params[:parameters]
      assert_equal "gpt-4o", params[:parameters][:model]
      assert_equal "json_object", params[:parameters][:response_format][:type]
      
      # Validate messages
      messages = params[:parameters][:messages]
      assert_equal 1, messages.length
      assert_equal "user", messages[0][:role]
      
      # Validate content (text + image)
      content = messages[0][:content]
      assert_equal 2, content.length
      assert_equal "text", content[0][:type]
      assert_equal "image_url", content[1][:type]
      
      # Validate image URL format
      image_url = content[1][:image_url][:url]
      assert_match(/^data:image\/png;base64,/, image_url)
      
      # Validate base64 is valid PNG
      base64_part = image_url.gsub(/^data:image\/png;base64,/, '')
      decoded = Base64.decode64(base64_part)
      assert decoded.bytesize >= 8, "Decoded PNG should have at least 8 bytes"
      
      png_signature = "\x89PNG\r\n\x1a\n".b
      assert_equal png_signature, decoded[0..7], "Should have valid PNG signature"
      
      true
    end
    
    service.instance_variable_set(:@openai_client, mock_client)
    
    # Step 3: Run the complete workflow
    elements = service.detect_elements(use_ocr: false, use_vision_api: true)
    
    # Step 4: Validate results
    assert_kind_of Array, elements
    assert elements.length > 0, "Should find elements from Vision API"
    assert_equal 2, elements.length, "Should find 2 elements"
    
    # Validate element structure
    button_element = elements.find { |e| e[:type] == "button" }
    assert_not_nil button_element, "Should find button element"
    assert_equal "Submit", button_element[:text]
    assert_equal 100, button_element[:position][:x]
    
    input_element = elements.find { |e| e[:type] == "input" }
    assert_not_nil input_element, "Should find input element"
    assert_equal "Email", input_element[:text]
    
    # Verify all mocks were called
    assert called, "OpenAI client should have been called"
    @mock_browser_service.verify
    mock_client.verify
  end
  
  def test_workflow_handles_invalid_png_gracefully
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock invalid PNG data
    invalid_data = "This is not PNG" * 10
    invalid_base64 = Base64.strict_encode64(invalid_data)
    
    @mock_browser_service.expect(:screenshot_base64, invalid_base64, [{ full_page: false }])
    @mock_browser_service.expect(:current_url, "https://example.com", [])
    
    # Mock OpenAI client (should not be called)
    mock_client = Minitest::Mock.new
    service.instance_variable_set(:@openai_client, mock_client)
    
    # Run workflow
    elements = service.detect_elements(use_ocr: false, use_vision_api: true)
    
    # Should return empty array without calling API
    assert_equal [], elements
    assert_equal 0, mock_client.expectations.size, "OpenAI should not be called for invalid PNG"
    
    @mock_browser_service.verify
  end
  
  def test_workflow_handles_missing_screenshot
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock nil screenshot
    @mock_browser_service.expect(:screenshot_base64, nil, [{ full_page: false }])
    
    elements = service.detect_elements
    
    assert_equal [], elements, "Should return empty array when screenshot is nil"
    @mock_browser_service.verify
  end
  
  def test_png_validation_in_workflow
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Test that PNG validation happens at the right stage
    # The service should validate before sending to Vision API
    
    @mock_browser_service.expect(:screenshot_base64, @valid_png_base64, [{ full_page: false }])
    @mock_browser_service.expect(:current_url, "https://example.com", [])
    
    mock_client = Minitest::Mock.new
    mock_client.expect(:chat, { "choices" => [{ "message" => { "content" => { "elements" => [] }.to_json } }] }, [Hash])
    service.instance_variable_set(:@openai_client, mock_client)
    
    # This should succeed because PNG is valid
    elements = service.detect_elements(use_ocr: false, use_vision_api: true)
    
    assert_kind_of Array, elements
    mock_client.verify  # Should have been called because PNG is valid
  end
end
