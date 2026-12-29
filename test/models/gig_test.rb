require 'test_helper'

class GigTest < ActiveSupport::TestCase

  # Fixtures: gig 1 has two gigmedia rows and no setlist links; gig 2 has neither

  test "with_media finds a gig with its own media, once" do
    assert_equal [1], gig_ids_with_media
    assert_equal [2], gig_ids_without_media
  end

  test "with_media finds a gig whose only media is a setlist link" do
    add_setlist_song(MediaLink: "https://example.com/song")

    assert_equal [1, 2], gig_ids_with_media
    assert_empty gig_ids_without_media
  end

  test "with_media ignores blank setlist links" do
    add_setlist_song(MediaLink: "")
    add_setlist_song(MediaLink: nil)

    assert_equal [1], gig_ids_with_media
    assert_equal [2], gig_ids_without_media
  end

  private

  def add_setlist_song(attributes)
    Gigset.create!(GIGID: 2, SONGID: 1, Song: "Madonna of the Wasps", **attributes)
  end

  def gig_ids_with_media
    Gig.quick_query("with_media", nil).pluck(:GIGID).sort
  end

  def gig_ids_without_media
    Gig.quick_query("with_media", "without").pluck(:GIGID).sort
  end

end
