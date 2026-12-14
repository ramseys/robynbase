require 'test_helper'

# The sort links on every category listing (the column headers and the mobile sort bar)
# are built from the request's own query string. url_for used to read some of its keys as
# routing options rather than query params, so a crafted URL could rewrite every sort
# link - e.g. ?script_name=javascript:... made each one a javascript: link (reflected XSS).
class SortLinksTest < ActionDispatch::IntegrationTest

  # One search per category listing, each matching at least one fixture so the table
  # (and with it the sort links) is rendered
  LISTINGS = {
    "/gigs/index"         => { search_type: "venue", search_value: "roundhouse" },
    "/songs/index"        => { search_type: "all", search_value: "" },
    "/compositions/index" => { search_type: "all", search_value: "" },
    "/venues/index"       => { search_type: "city", search_value: "london" }
  }.freeze

  # Query keys url_for would have treated as routing options rather than query params:
  # script_name was prepended to every sort link's href (the reflected XSS); the rest
  # either redirected the links or, naming a route that doesn't exist, made the page 500
  SMUGGLED_PARAMS = {
    "script_name" => { script_name: "javascript:alert(document.domain)//" },
    "route keys"  => { controller: "users", action: "destroy", anchor: "x", host: "evil.example", only_path: "false" }
  }.freeze

  SORT_LINKS = "a.sortable-header, .mobile-sort-bar a[href]".freeze

  LISTINGS.each do |path, search|
    SMUGGLED_PARAMS.each do |label, smuggled|
      test "#{path} sort links ignore #{label} smuggled into the query string" do
        get path, params: search.merge(smuggled)
        assert_response :success

        hrefs = css_select(SORT_LINKS).map { |link| link["href"] }
        assert hrefs.any?, "the listing renders sort links"

        hrefs.each do |href|
          assert href.start_with?("#{path}?"), "sort link stays on the listing: #{href}"
        end
      end
    end

    test "#{path} sort links keep the search and set the sort" do
      get path, params: search
      assert_response :success

      links = css_select("a.sortable-header")
      assert links.any?, "the listing renders column headers"

      links.each do |link|
        query = Rack::Utils.parse_query(URI.parse(link["href"]).query)

        assert_equal search[:search_type], query["search_type"]
        assert_equal search[:search_value], query["search_value"]
        assert query["sort"].present?, "the link names a sort column: #{link["href"]}"
        assert_includes %w[asc desc], query["direction"]
      end
    end
  end

end
