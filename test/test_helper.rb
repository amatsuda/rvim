# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)

require 'rvim'
require 'test-unit'

# Stands in for the OS clipboard tool (Rvim::SystemClipboard.stand_in):
# `read` answers `text`, and each `write` is kept in `writes`.
class FakeClipboard
  attr_accessor :text
  attr_reader :writes

  def initialize(text = '')
    @text = text
    @writes = []
  end

  def read
    @text
  end

  def write(str)
    @writes << str
  end
end
