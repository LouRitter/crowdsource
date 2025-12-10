require "test_helper"
require "base64"

class VisualElementDetectionServiceTest < ActiveSupport::TestCase
  def setup
    # Create a minimal valid PNG image (1x1 pixel)
    # This is a real minimal PNG that will pass validation
    @valid_png_data = [
      "\x89PNG\r\n\x1a\n",           # PNG signature (8 bytes)
      "\x00\x00\x00\r",               # IHDR chunk length (13 bytes)
      "IHDR",                         # Chunk type
      "\x00\x00\x00\x01",             # Width: 1
      "\x00\x00\x00\x01",             # Height: 1
      "\x08\x06\x00\x00\x00",         # Bit depth: 8, Color type: 6 (RGBA), Compression: 0, Filter: 0, Interlace: 0
      "\x1a\x25\xae\x24",             # CRC for IHDR
      "\x00\x00\x00\x00",             # IDAT chunk length (0 for minimal)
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
  
  def test_screenshot_capture_workflow
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Step 1: Mock screenshot capture
    @mock_browser_service.expect(:screenshot_base64, @valid_png_base64, [{ full_page: false }])
    
    screenshot_base64 = service.send(:capture_screenshot, full_page: false)
    
    assert_not_nil screenshot_base64
    assert_equal @valid_png_base64, screenshot_base64
    assert screenshot_base64.length > 50, "Base64 should be substantial length"
    
    @mock_browser_service.verify
  end
  
  def test_png_validation_workflow
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Test that valid PNG passes validation
    clean_base64 = @valid_png_base64.gsub(/^data:image\/[^;]+;base64,/, '')
    decoded = Base64.decode64(clean_base64)
    
    assert decoded.bytesize >= 8, "Decoded PNG should have at least 8 bytes"
    
    png_signature = "\x89PNG\r\n\x1a\n".b
    first_8_bytes = decoded[0..7]
    
    assert_equal png_signature, first_8_bytes, "Should have valid PNG signature"
  end
  
  def test_ocr_workflow_with_valid_png
    skip "OCR not available" unless defined?(RTesseract) && RTesseract
    
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Test OCR with valid PNG
    elements = service.send(:detect_via_ocr, @valid_png_base64)
    
    assert_kind_of Array, elements
    # OCR might find 0 elements on a 1x1 pixel image, which is fine
  end
  
  def test_ocr_workflow_rejects_invalid_png
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Test with invalid data (not PNG)
    invalid_data = "This is not PNG data" * 10
    invalid_base64 = Base64.strict_encode64(invalid_data)
    
    elements = service.send(:detect_via_ocr, invalid_base64)
    
    assert_equal [], elements, "Should return empty array for invalid PNG"
  end
  
  def test_vision_api_workflow_with_valid_png
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock OpenAI client
    mock_client = Minitest::Mock.new
    mock_response = {
      "choices" => [{
        "message" => {
          "content" => {
            "elements" => [
              {
                "type" => "button",
                "text" => "Click Me",
                "position" => { "x" => 100, "y" => 50, "width" => 80, "height" => 30 },
                "purpose" => "Submit form"
              }
            ]
          }.to_json
        }
      }]
    }
    
    # Verify the request format
    called = false
    mock_client.expect(:chat, mock_response) do |params|
      called = true
      messages = params[:parameters][:messages]
      assert_equal 1, messages.length, "Should have one message"
      content = messages[0][:content]
      assert_equal 2, content.length, "Should have text and image"
      assert_equal "text", content[0][:type]
      assert_equal "image_url", content[1][:type]
      image_url = content[1][:image_url][:url]
      assert_match(/^data:image\/png;base64,/, image_url, "Image URL should have correct format")
      # Verify the base64 after the prefix is valid
      base64_part = image_url.gsub(/^data:image\/png;base64,/, '')
      decoded = Base64.decode64(base64_part)
      assert decoded.bytesize >= 8, "Decoded image should have at least 8 bytes"
      true
    end
    
    service.instance_variable_set(:@openai_client, mock_client)
    
    elements = service.send(:detect_via_vision_api, @valid_png_base64)
    
    assert_kind_of Array, elements
    assert called, "OpenAI client should have been called"
    mock_client.verify
  end
  
  def test_vision_api_workflow_rejects_invalid_png
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock OpenAI client (should not be called)
    mock_client = Minitest::Mock.new
    service.instance_variable_set(:@openai_client, mock_client)
    
    # Test with invalid PNG
    invalid_data = "Not PNG" * 20
    invalid_base64 = Base64.strict_encode64(invalid_data)
    
    elements = service.send(:detect_via_vision_api, invalid_base64)
    
    assert_equal [], elements, "Should return empty array for invalid PNG"
    # OpenAI client should not be called for invalid PNG
    assert_equal 0, mock_client.expectations.size
  end
  
  def test_full_detection_workflow_one_step
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock screenshot capture
    @mock_browser_service.expect(:screenshot_base64, @valid_png_base64, [{ full_page: false }])
    @mock_browser_service.expect(:current_url, "https://example.com", [])
    
    # Mock OpenAI client (for Vision API)
    mock_client = Minitest::Mock.new
    mock_response = {
      "choices" => [{
        "message" => {
          "content" => {
            "elements" => [
              {
                "type" => "link",
                "text" => "Home",
                "position" => { "x" => 10, "y" => 10, "width" => 50, "height" => 20 },
                "purpose" => "Navigate to home"
              }
            ]
          }.to_json
        }
      }]
    }
    mock_client.expect(:chat, mock_response, [Hash])
    service.instance_variable_set(:@openai_client, mock_client)
    
    # Run full detection workflow (skip OCR to speed up)
    elements = service.detect_elements(use_ocr: false, use_vision_api: true)
    
    assert_kind_of Array, elements
    assert elements.length > 0, "Should find elements from Vision API"
    assert_equal "link", elements[0][:type]
    assert_equal "Home", elements[0][:text]
    
    @mock_browser_service.verify
    mock_client.verify
  end
  
  def test_handles_missing_screenshot_gracefully
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Mock browser service to return nil
    @mock_browser_service.expect(:screenshot_base64, nil, [{ full_page: false }])
    
    elements = service.detect_elements
    
    assert_equal [], elements, "Should return empty array when screenshot fails"
    @mock_browser_service.verify
  end
  
  def test_handles_base64_with_data_uri_prefix
    service = VisualElementDetectionService.new(@mock_browser_service)
    
    # Base64 with data URI prefix
    base64_with_prefix = "data:image/png;base64,#{@valid_png_base64}"
    
    # Should strip prefix and work correctly
    elements_ocr = service.send(:detect_via_ocr, base64_with_prefix)
    assert_kind_of Array, elements_ocr
  end
  
  def test_png_signature_validation
    # Valid PNG signature
    valid_signature = "\x89PNG\r\n\x1a\n".b
    assert_equal 8, valid_signature.bytesize
    
    # Test that our valid PNG data has the signature
    assert_equal valid_signature, @valid_png_data[0..7]
  end
end
