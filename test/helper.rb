# Minimal test harness: minitest is not available on every host's Ruby.
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "brewfleet"
require "tmpdir"
require "fileutils"

class AssertionFailed < StandardError; end

$brewfleet_tests = []
$brewfleet_failures = []

def test(name, &block)
  $brewfleet_tests << [name, block]
end

def assert(cond, msg = "assertion failed")
  raise AssertionFailed, msg unless cond
end

def assert_equal(expected, actual, msg = nil)
  return if expected == actual
  raise AssertionFailed, "#{msg || "not equal"}\n  expected: #{expected.inspect}\n    actual: #{actual.inspect}"
end

def assert_raises(klass)
  yield
rescue klass => e
  e
else
  raise AssertionFailed, "expected #{klass} to be raised"
end

def tmpdir(&block)
  Dir.mktmpdir("brewfleet-test", &block)
end

at_exit do
  next if $brewfleet_tests.empty?
  failed = 0
  $brewfleet_tests.each do |name, block|
    begin
      block.call
    rescue Exception => e # rubocop:disable Lint/RescueException
      failed += 1
      puts "FAIL #{name}\n  #{e.class}: #{e.message}\n  #{e.backtrace.first(3).join("\n  ")}"
    end
  end
  puts "#{$brewfleet_tests.size - failed}/#{$brewfleet_tests.size} passed"
  $stdout.flush
  exit!(failed.zero? ? 0 : 1)
end
