# frozen_string_literal: true

module Claricle
  # The conversion entry points that used to live in eikogram-svg.
  #
  # eikogram-svg owns the SVG model; conversion is the hub's concern and its
  # backends are the absorbed Claricle::Emfsvg and Claricle::Postsvg
  # transformers. These wrappers keep the pairwise methods the handlers
  # dispatch to: `from_content(...).to_svg / to_eps / to_ps / to_emf`,
  # returning an object whose `content` is the converted bytes.
  module Backends
    # Common byte container for a converted/source vector image.
    class Image
      class << self
        def from_path(path)
          new(File.read(path, mode: "rb"), path)
        end

        def from_content(content)
          new(content)
        end
      end

      attr_reader :content, :initial_path

      def initialize(content = nil, initial_path = nil)
        @content = content
        @initial_path = initial_path
      end
    end

    # EMF bytes. `to_svg` renders through the EMF -> SVG transformer;
    # `to_eps` / `to_ps` go through the SVG model.
    class Emf < Image
      def self.default_extension = "emf"
      def self.mimetype = "image/emf"
      def self.alternative_mimetypes = ["application/x-msmetafile"]
      def self.all_mimetypes = [mimetype] + alternative_mimetypes

      def to_svg
        Svg.from_content(Emfsvg.from_bytes(content))
      end

      def to_eps
        to_svg.to_eps
      end

      def to_ps
        to_svg.to_ps
      end

      def height
        bounds = parse_header_bounds
        return super unless bounds

        bounds.bottom - bounds.top
      end

      def width
        bounds = parse_header_bounds
        return super unless bounds

        bounds.right - bounds.left
      end

      private

      def parse_header_bounds
        Eikogram::Emf.parse(content).header.bounds
      rescue StandardError
        nil
      end
    end

    # PostScript-family source (EPS or PS) sharing the bounding-box
    # dimension lookup.
    class Postscript < Image
      def self.mimetype = "application/postscript"

      def height
        bbox = parse_bounding_box
        return super unless bbox

        bbox[:ury] - bbox[:lly]
      end

      def width
        bbox = parse_bounding_box
        return super unless bbox

        bbox[:urx] - bbox[:llx]
      end

      private

      def parse_bounding_box
        # Look for %%BoundingBox: llx lly urx ury
        match = content.match(/^%%BoundingBox:\s+(-?\d+)\s+(-?\d+)\s+(-?\d+)\s+(-?\d+)/m)
        return nil unless match

        {
          llx: match[1].to_f,
          lly: match[2].to_f,
          urx: match[3].to_f,
          ury: match[4].to_f
        }
      end
    end

    # EPS bytes.
    class Eps < Postscript
      def self.default_extension = "eps"

      def to_svg
        Svg.from_content(Postsvg.convert(content))
      end

      def to_ps
        to_svg.to_ps
      end

      def to_emf
        to_svg.to_emf
      end
    end

    # PS bytes.
    class Ps < Postscript
      def self.default_extension = "ps"

      def to_svg
        Svg.from_content(Postsvg.convert(content))
      end

      def to_eps
        to_svg.to_eps
      end

      def to_emf
        to_svg.to_emf
      end
    end

    # SVG content. Normalized through the eikogram-svg SVG model, then
    # handed to the absorbed transformers for each target.
    class Svg < Image
      def self.default_extension = "svg"
      def self.mimetype = "image/svg+xml"

      def self.from_content(content)
        new(normalize(content))
      end

      def self.normalize(content)
        Eikogram::Svg::Svg.from_content(content).content
      end

      def to_emf
        Emf.from_content(Emfsvg.from_svg(content))
      end

      def to_eps
        Eps.from_content(Postsvg.to_eps(content))
      end

      def to_ps
        Ps.from_content(Postsvg.to_ps(content))
      end
    end
  end
end
