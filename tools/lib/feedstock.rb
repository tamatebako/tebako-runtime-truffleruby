# frozen_string_literal: true

# Copyright (c) 2026 [Ribose Inc](https://www.ribose.com).
# All rights reserved.
# This file is a part of the Tebako project.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
# ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
# TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
# POSSIBILITY OF SUCH DAMAGE.

require "yaml"

# The feedstock's release-shape model (spec 00 §10 — SSOT flow, never a
# second hand-authored copy): the release-time audit
# (tools/audit_release.rb) reads the expected (flavor × platform) matrix
# FROM the build workflow's own matrix block (the owner of what gets
# built) and the version pins FROM Tebakofile (the owner of every
# version/digest literal). Both readers fail closed: a shape they do not
# recognize is a named error, never a guess.
#
# The truffleruby shape, against the openjdk original this mirrors:
# every leg is POSIX (upstream ships no truffleruby windows build), so a
# platform leg pairs two spellings — no exe_suffix; the matrix narrows
# the cartesian with an `exclude:` arm (the jvm flavor follows the
# graalvm owner's coverage — no linux-gnu-arm64 leg), never an
# `include:` one; a tag ships exactly ONE flavor (the one whose wrapper
# line IS the tag — the publish job's select step answers the same
# rule), so the expected served set is the published flavor's legs, not
# the whole matrix; and the two monoliths (manifest.json,
# SHA256SUMS.txt) ARE served names here (trr#140) — the audit expects
# them beside the legs' write-once names.
module Feedstock
  class FeedstockError < StandardError; end

  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  RECIPE_BASENAME = "Tebakofile"
  MATRIX_RELPATH = ".github/workflows/build-payload.yml"

  # One platform leg of the build matrix: the spec 03 triplet (the
  # registry row key) and the release-asset platform (the asset-name
  # segment) — the platform's two spellings, paired by the workflow
  # matrix (their single owner in this repo).
  PlatformLeg = Struct.new(:triplet, :asset_platform)

  # The derived release monoliths (trr#140): the publish job renders
  # them from the served shards and uploads them as the release index +
  # trust anchor — served names, signed like every other.
  MONOLITH_NAMES = ["manifest.json", "SHA256SUMS.txt"].freeze

  module_function

  def recipe_path(env = ENV)
    env["RECIPE_PATH"] || File.join(REPO_ROOT, RECIPE_BASENAME)
  end

  def matrix_path(env = ENV)
    env["MATRIX_PATH"] || File.join(REPO_ROOT, MATRIX_RELPATH)
  end

  def recipe(env = ENV)
    data = YAML.load_file(recipe_path(env))
    unless data.is_a?(Hash) && data["flavors"].is_a?(Hash) && data["runtime"].is_a?(Hash)
      raise FeedstockError, "NAMED FAILURE: #{recipe_path(env)} carries no flavors:/runtime: blocks — not a runtime recipe"
    end

    data
  end

  # The flavor's wrapper line (the release tag's bare version — the tag
  # IS the tebako product line). flavors.<flavor>.wrapper_tebako wins
  # over the shared runtime.wrapper_tebako — pins.rb's rule: the jvm
  # flavor rides its own line so the two flavors coexist in one store.
  def wrapper_tebako(flavor, env = ENV)
    line = recipe(env).dig("flavors", flavor, "wrapper_tebako") ||
           recipe(env).fetch("runtime")["wrapper_tebako"]
    return line if line.is_a?(String) && !line.empty?

    raise FeedstockError,
          "NAMED FAILURE: #{recipe_path(env)} carries no wrapper_tebako for flavor " \
          "'#{flavor}' (flavors.#{flavor}.wrapper_tebako or runtime.wrapper_tebako)"
  end

  # The flavor's published truffleruby version (Tebakofile's
  # flavors.<flavor>.upstream.version — the version pin's single owner).
  def flavor_version(flavor, env = ENV)
    version = recipe(env).dig("flavors", flavor, "upstream", "version")
    return version.to_s if version

    raise FeedstockError,
          "NAMED FAILURE: #{recipe_path(env)} carries no flavors.#{flavor}.upstream.version"
  end

  # The flavor's distribution identity (Tebakofile's
  # flavors.<flavor>.implementation — tebako#716's language segment of
  # the runtime pair's name; "truffleruby" on both modes).
  def flavor_implementation(flavor, env = ENV)
    implementation = recipe(env).dig("flavors", flavor, "implementation")
    return implementation if implementation.is_a?(String) && implementation.match?(/\A[a-z0-9]+\z/)

    raise FeedstockError,
          "NAMED FAILURE: #{recipe_path(env)} carries no flavors.#{flavor}.implementation " \
          "(a dash-free [a-z0-9]+ segment) — the pair's name composes it"
  end

  # The flavor a tag ships (spec 28 §8 — the mode rides the tebako
  # line): the ONE flavor whose wrapper line equals the tag's bare
  # version. Zero matches (a tag on no flavor's line) and two matches
  # (two flavors on one line — they would collide in one store) are
  # both the named refusals the publish job's select step makes.
  def published_flavor(version, env = ENV)
    matches = recipe(env).fetch("flavors").keys.select { |flavor| wrapper_tebako(flavor, env) == version }
    return matches.first if matches.size == 1

    raise FeedstockError,
          "NAMED FAILURE: tag v#{version} matches #{matches.size} flavors' wrapper lines " \
          "(#{matches.empty? ? 'none' : matches.join(', ')}) — a tag ships exactly ONE flavor"
  end

  # The build legs' flavor axis, flowed from the build workflow's matrix
  # (the owner of what gets built). A matrix moved to include:-style (or
  # otherwise unrecognizable) is a named refusal.
  def matrix_flavors(env = ENV)
    flavors = matrix_block(env)["flavor"]
    return flavors if flavors.is_a?(Array) && flavors.all? { |f| f.is_a?(String) } && !flavors.empty?

    raise FeedstockError,
          "NAMED FAILURE: #{matrix_path(env)} build matrix carries no plain `flavor:` list — " \
          "the release tools read the leg set from it"
  end

  # The build legs' platforms, flowed from the build workflow's matrix
  # as PlatformLeg rows (triplet + asset_platform, paired there and
  # nowhere else). A platform row missing either spelling is a named
  # refusal.
  def matrix_platforms(env = ENV)
    rows = matrix_block(env)["platform"]
    unless rows.is_a?(Array) && !rows.empty?
      raise FeedstockError,
            "NAMED FAILURE: #{matrix_path(env)} build matrix carries no plain `platform:` list — " \
            "the release tools read the leg set from it"
    end

    rows.map { |row| platform_leg(row, env) }
  end

  # The matrix's exclude: arm — the (flavor, triplet) pairs the plain
  # cartesian does NOT build (the jvm flavor's aarch64-linux-gnu leg
  # waits on the graalvm owner's coverage — a declared exclusion, never
  # a silent omission). Each row must name a flavor the axis declares
  # and a platform row the axis carries; an exclude that names no
  # cartesian leg is a named refusal (the model would otherwise audit a
  # matrix that is not the one written). Absent exclude: is fine.
  def matrix_exclude_pairs(env = ENV)
    rows = matrix_block(env)["exclude"]
    return [] if rows.nil?
    unless rows.is_a?(Array)
      raise FeedstockError,
            "NAMED FAILURE: #{matrix_path(env)} build matrix exclude: is not a list — " \
            "the release tools read the excluded legs from it"
    end

    cartesian = matrix_flavors(env).product(matrix_platforms(env))
    rows.map do |row|
      flavor = row.is_a?(Hash) && row["flavor"]
      platform = row.is_a?(Hash) && row["platform"]
      unless flavor.is_a?(String) && platform.is_a?(Hash)
        raise FeedstockError,
              "NAMED FAILURE: #{matrix_path(env)} build matrix exclude row lacks " \
              "flavor/platform: #{row.inspect}"
      end
      unless matrix_flavors(env).include?(flavor)
        raise FeedstockError,
              "NAMED FAILURE: #{matrix_path(env)} build matrix exclude row names unknown " \
              "flavor #{flavor.inspect} (the axis declares: #{matrix_flavors(env).join(', ')})"
      end

      leg = platform_leg(platform, env)
      unless cartesian.any? { |f, l| f == flavor && l.triplet == leg.triplet }
        raise FeedstockError,
              "NAMED FAILURE: #{matrix_path(env)} build matrix exclude row names no cartesian " \
              "leg #{flavor}/#{leg.triplet} — the exclusion must narrow the plain axes"
      end

      [flavor, leg.triplet]
    end
  end

  # The leg set one flavor builds: the plain cartesian minus the
  # exclude arm, filtered to the flavor.
  def matrix_legs(flavor, env = ENV)
    excluded = matrix_exclude_pairs(env)
    matrix_platforms(env).reject { |leg| excluded.include?([flavor, leg.triplet]) }
  end

  # The spec 13 release-asset stem grammar over recipe-owned values —
  # tebako-runtime-<line>-<implementation>-<ver>-<asset-platform>
  # (tebako#716's language segment is the flavor's implementation;
  # tools/pins.rb and tools/build compose the same grammar; the line is
  # the FLAVOR's own wrapper pin).
  def runtime_stem(flavor, asset_platform, env = ENV)
    "tebako-runtime-#{wrapper_tebako(flavor, env)}-#{flavor_implementation(flavor, env)}" \
      "-#{flavor_version(flavor, env)}-#{asset_platform}"
  end

  # The write-once names one leg owns (spec 13 §2a): the pair (wrapper
  # exe + env image), each asset's .sha256 sidecar, the blksum sidecar
  # and its own .sha256 (spec 39 §3), and the package's
  # .manifest.json shard. Every leg is POSIX — the exe carries no
  # suffix.
  def leg_asset_names(flavor, leg, env = ENV)
    stem = runtime_stem(flavor, leg.asset_platform, env)
    [stem, "#{stem}.sha256",
     "#{stem}.tfs", "#{stem}.tfs.sha256",
     "#{stem}.tfs.blksum.json", "#{stem}.tfs.blksum.json.sha256",
     "#{stem}.manifest.json"]
  end

  # The whole served set a tag ships: the published flavor's legs' names
  # plus the two derived monoliths — and, on signing-enabled lines,
  # every name's detached .asc (spec 09 §5's no-fold rule).
  def expected_asset_names(version, signing: false, env: ENV)
    flavor = published_flavor(version, env)
    names = matrix_legs(flavor, env).flat_map { |leg| leg_asset_names(flavor, leg, env) } + MONOLITH_NAMES
    names.sort!
    names += names.map { |name| "#{name}.asc" } if signing
    names
  end

  def matrix_block(env = ENV)
    workflow = YAML.load_file(matrix_path(env))
    block = workflow.is_a?(Hash) && workflow.dig("jobs", "build", "strategy", "matrix")
    return block if block.is_a?(Hash)

    raise FeedstockError,
          "NAMED FAILURE: #{matrix_path(env)} carries no jobs.build.strategy.matrix block — " \
          "the release tools read the leg set from it"
  end

  # One platform row → one PlatformLeg, fail-closed on the two
  # spellings (shared by the platform: axis and the exclude: arm).
  def platform_leg(row, env)
    triplet = row.is_a?(Hash) && row["triplet"]
    asset = row.is_a?(Hash) && row["asset_platform"]
    unless triplet.is_a?(String) && asset.is_a?(String)
      raise FeedstockError,
            "NAMED FAILURE: #{matrix_path(env)} build matrix platform row lacks " \
            "triplet/asset_platform: #{row.inspect}"
    end

    PlatformLeg.new(triplet, asset)
  end
end
