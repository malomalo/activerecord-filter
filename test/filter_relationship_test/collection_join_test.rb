require 'test_helper'

# When a collection filter semi-joins and when it uses a join: the query's own
# joins, cases the subquery doesn't support, Sunstone models and composite keys.
class CollectionJoinTest < ActiveSupport::TestCase

  schema do
    create_table "users", force: :cascade do |t|
      t.string "name"
    end

    create_table "accounts", force: :cascade do |t|
      t.string  "name"
      t.integer "owner_id"
    end

    create_table "photos", force: :cascade do |t|
      t.integer "account_id"
      t.integer "uploader_id"
      t.string  "format"
      t.string  "imageable_type"
      t.integer "imageable_id"
    end

    create_table "comments", force: :cascade do |t|
      t.integer "photo_id"
      t.integer "parent_id"
      t.string  "body"
    end

    create_table "tags", force: :cascade do |t|
      t.string "name"
    end

    create_table "accounts_tags", id: false, force: :cascade do |t|
      t.integer "account_id", null: false
      t.integer "tag_id", null: false
    end

    create_table "notes", force: :cascade do |t|
      t.string  "notable_type"
      t.integer "notable_id"
      t.string  "body"
    end

    create_table "widgets", force: :cascade do |t|
      t.string "name"
    end

    create_table "shelves", primary_key: [:aisle, :position], force: :cascade do |t|
      t.integer "aisle"
      t.integer "position"
    end

    create_table "books", force: :cascade do |t|
      t.integer "shelf_aisle"
      t.integer "shelf_position"
      t.string  "title"
    end
  end

  class User < ActiveRecord::Base
    has_many :accounts, foreign_key: :owner_id
  end

  class Account < ActiveRecord::Base
    belongs_to :owner, class_name: 'CollectionJoinTest::User'
    has_many :photos
    has_many :comments, through: :photos
    has_and_belongs_to_many :tags
    # Not supported by the subquery:
    has_many :commented_photos, through: :comments, source: :photo          # :through a :through
    has_many :uploaded_by, through: :photos, source: :imageable, source_type: 'CollectionJoinTest::User'
    has_many :commented_photos_only, -> { joins(:comments) }, class_name: 'CollectionJoinTest::Photo'
  end

  class Photo < ActiveRecord::Base
    belongs_to :account
    belongs_to :uploader, class_name: 'CollectionJoinTest::User'
    belongs_to :imageable, polymorphic: true
    has_many :comments
    has_many :comment_replies, through: :comments, source: :replies         # target and through on one table

    filter_on :uploaded_by_name, :uploader do |klass, table, key, value, relation_trail, alias_tracker|
      User.arel_table[:name].eq(value)
    end
  end

  class Comment < ActiveRecord::Base
    belongs_to :photo
    has_many :replies, class_name: 'CollectionJoinTest::Comment', foreign_key: :parent_id
  end

  class Tag < ActiveRecord::Base
  end

  # An association declared on an abstract class and inherited.
  class AbstractRecord < ActiveRecord::Base
    self.abstract_class = true
    has_many :notes, as: :notable, class_name: 'CollectionJoinTest::Note'
  end

  class Widget < AbstractRecord
  end

  class Note < ActiveRecord::Base
    belongs_to :notable, polymorphic: true
  end

  class Shelf < ActiveRecord::Base
    has_many :books, foreign_key: [:shelf_aisle, :shelf_position]
  end

  class Book < ActiveRecord::Base
    belongs_to :shelf, foreign_key: [:shelf_aisle, :shelf_position]
  end

  # Stands in for a model on a Sunstone connection without loading Sunstone.
  class SunstoneAccount < ActiveRecord::Base
    self.table_name = 'accounts'
    def self.sunstone? = true

    has_many :photos, foreign_key: :account_id, class_name: 'CollectionJoinTest::SunstonePhoto'
    has_many :comments, through: :photos
    has_many :commented_photos, through: :comments, source: :photo
    has_and_belongs_to_many :tags, join_table: 'accounts_tags', foreign_key: :account_id, class_name: 'CollectionJoinTest::Tag'
  end

  class SunstonePhoto < ActiveRecord::Base
    self.table_name = 'photos'
    def self.sunstone? = true

    has_many :comments, foreign_key: :photo_id, class_name: 'CollectionJoinTest::SunstoneComment'
  end

  class SunstoneComment < ActiveRecord::Base
    self.table_name = 'comments'
    def self.sunstone? = true

    belongs_to :photo, class_name: 'CollectionJoinTest::SunstonePhoto'
  end

  setup do
    [Note, Widget, Comment, Photo, Account, User, Tag, Book, Shelf].each(&:delete_all)
    ActiveRecord::Base.connection.execute('DELETE FROM accounts_tags')
  end

  # The query's own joins ----------------------------------------------------

  test "joins: the filter goes on the query's join" do
    query = Account.joins(:photos).filter(photos: {format: 'jpg'})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL

    account = Account.create!(name: 'a')
    account.photos.create!(format: 'jpg')
    account.photos.create!(format: 'png')
    # The joined rows are narrowed, not only the accounts.
    assert_equal ['jpg'], query.pluck('photos.format')
  end

  test "joins after filter: the filter goes on the query's join" do
    assert_sql(<<-SQL, Account.filter(photos: {format: 'jpg'}).joins(:photos))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL
  end

  test "left_outer_joins: the filter goes on the query's join" do
    assert_sql(<<-SQL, Account.left_outer_joins(:photos).filter(photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL
  end

  test "nested joins are used at the same path" do
    assert_sql(<<-SQL, Account.left_outer_joins(photos: :comments).filter(photos: {comments: {body: 'x'}}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      LEFT OUTER JOIN comments ON comments.photo_id = photos.id
      WHERE comments.body = 'x'
    SQL

    assert_sql(<<-SQL, Account.joins([{photos: [:comments]}]).filter(photos: {comments: {body: 'x'}}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      INNER JOIN comments ON comments.photo_id = photos.id
      WHERE comments.body = 'x'
    SQL

    # Under a belongs_to, with the alias Rails gives the second accounts.
    assert_sql(<<-SQL, Account.joins(owner: :accounts).filter(owner: {accounts: {name: 'x'}}))
      SELECT accounts.* FROM accounts
      INNER JOIN users ON users.id = accounts.owner_id
      INNER JOIN accounts accounts_users ON accounts_users.owner_id = users.id
      WHERE accounts_users.name = 'x'
    SQL
  end

  test "a deeper collection that isn't joined is semi-joined from the joined table" do
    assert_sql(<<-SQL, Account.joins(:photos).filter(photos: {comments: {body: 'x'}}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.id IN (SELECT comments.photo_id FROM comments WHERE comments.body = 'x')
    SQL
  end

  test "joins of another association or another path are not used" do
    assert_sql(<<-SQL, Account.joins(:owner).filter(photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      INNER JOIN users ON users.id = accounts.owner_id
      WHERE accounts.id IN (SELECT photos.account_id FROM photos WHERE photos.format = 'jpg')
    SQL

    # comments is joined under photos, not at the top level
    assert_sql(<<-SQL, Account.joins(photos: :comments).filter(comments: {body: 'x'}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      INNER JOIN comments ON comments.photo_id = photos.id
      WHERE accounts.id IN (
        SELECT photos.account_id FROM comments
        INNER JOIN photos ON comments.photo_id = photos.id
        WHERE comments.body = 'x'
      )
    SQL
  end

  test "what the filter needs under a joined collection is joined, even when joins comes later" do
    expected = <<-SQL
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      LEFT OUTER JOIN users ON users.id = photos.uploader_id
      WHERE users.name = 'x'
    SQL
    assert_sql(expected, Account.joins(:photos).filter(photos: {uploader: {name: 'x'}}))
    assert_sql(expected, Account.filter(photos: {uploader: {name: 'x'}}).joins(:photos))
    # A filter_on's joins: as well
    assert_sql(expected, Account.joins(:photos).filter(photos: {uploaded_by_name: 'x'}))

    # and a polymorphic belongs_to, here and under a belongs_to
    assert_sql(<<-SQL, Comment.filter(photo: {imageable: {as: 'CollectionJoinTest::User', name: 'x'}}))
      SELECT comments.* FROM comments
      LEFT OUTER JOIN photos ON photos.id = comments.photo_id
      LEFT OUTER JOIN users ON users.id = photos.imageable_id AND photos.imageable_type = 'CollectionJoinTest::User'
      WHERE users.name = 'x'
    SQL
    assert_sql(<<-SQL, Account.joins(:photos).filter(photos: {imageable: {as: 'CollectionJoinTest::User', name: 'x'}}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      LEFT OUTER JOIN users ON users.id = photos.imageable_id AND photos.imageable_type = 'CollectionJoinTest::User'
      WHERE users.name = 'x'
    SQL
  end

  test "joins: _ids, presence, has_many :through and HABTM" do
    assert_sql(<<-SQL, Account.joins(:photos).filter(photo_ids: [1, 2]))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.id IN (1, 2)
    SQL

    assert_sql(<<-SQL, Account.left_outer_joins(:photos).filter(photos: false))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.id IS NULL
    SQL

    assert_sql(<<-SQL, Account.joins(:comments).filter(comments: {body: 'x'}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      INNER JOIN comments ON comments.photo_id = photos.id
      WHERE comments.body = 'x'
    SQL

    assert_sql(<<-SQL, Account.joins(:tags).filter(tags: {name: 'x'}))
      SELECT accounts.* FROM accounts
      INNER JOIN accounts_tags ON accounts_tags.account_id = accounts.id
      INNER JOIN tags ON tags.id = accounts_tags.tag_id
      WHERE tags.name = 'x'
    SQL

    # joins(:tags) joins the join table too
    assert_sql(<<-SQL, Account.joins(:tags).filter(accounts_tags: {tag_id: 1}))
      SELECT accounts.* FROM accounts
      INNER JOIN accounts_tags ON accounts_tags.account_id = accounts.id
      INNER JOIN tags ON tags.id = accounts_tags.tag_id
      WHERE accounts_tags.tag_id = 1
    SQL

    without = Account.create!(name: 'without')
    Account.create!(name: 'with').photos.create!(format: 'jpg')
    assert_equal [without.id], Account.left_outer_joins(:photos).filter(photos: false).map(&:id)
  end

  test "SQL string joins are not recognised" do
    assert_sql(<<-SQL, Account.joins('INNER JOIN photos ON photos.account_id = accounts.id').filter(photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE accounts.id IN (SELECT photos.account_id FROM photos WHERE photos.format = 'jpg')
    SQL
  end

  # eager_load and includes load every associated row; the filter only narrows
  # the parents.
  test "eager_load and includes are not used" do
    account = Account.create!(name: 'a')
    account.photos.create!(format: 'jpg')
    account.photos.create!(format: 'png')
    Account.create!(name: 'b').photos.create!(format: 'png')

    [
      Account.eager_load(:photos).filter(photos: {format: 'jpg'}),
      Account.includes(:photos).references(:photos).filter(photos: {format: 'jpg'}),
      Account.includes(:photos).filter(photos: {format: 'jpg'})
    ].each do |query|
      assert_match(/"accounts"."id" IN \(SELECT "photos"."account_id" FROM "photos" WHERE "photos"."format" = 'jpg'\)/, query.to_sql)
      assert_equal [account.id], query.map(&:id)
      assert_equal ['jpg', 'png'], query.first.photos.map(&:format).sort
    end
  end

  # Cases the subquery doesn't support -----------------------------------------

  test "unsupported collection filters raise unless the query joins the association" do
    {
      'a :through another :through' => [Account, :commented_photos, {format: 'jpg'}, /has_many :through another :through/],
      'source_type:' => [Account, :uploaded_by, {name: 'x'}, /source_type:/],
      'a scope that joins' => [Account, :commented_photos_only, {format: 'jpg'}, /joins, eager loads or sets from/],
      'a target on the through table' => [Photo, :comment_replies, {body: 'x'}, /same table \(comments\)/],
      'a filter_on with joins:' => [Account, :photos, {uploaded_by_name: 'x'}, /filter_on declared with joins:/]
    }.each do |name, (model, association, value, message)|
      error = assert_raises(ActiveRecord::UnkownFilterError, name) { model.filter(association => value).to_sql }
      assert_match(/#{model.name}##{association}/, error.message, name)
      assert_match(message, error.message, name)

      unless association == :photos
        assert_raises(ActiveRecord::UnkownFilterError, name) { model.filter(association => true).to_sql }
      end

      # Joined by the query, the filter goes on that join.
      query = model.joins(association).filter(association => value)
      assert_kind_of Array, query.to_a, name
      refute_match(/ IN \(SELECT/, query.to_sql, name)
    end

    assert_sql(<<-SQL, Account.joins(:commented_photos).filter(commented_photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      INNER JOIN photos photos_accounts_join ON photos_accounts_join.account_id = accounts.id
      INNER JOIN comments ON comments.photo_id = photos_accounts_join.id
      INNER JOIN photos ON photos.id = comments.photo_id
      WHERE photos.format = 'jpg'
    SQL
  end

  # Sunstone ---------------------------------------------------------------------

  # The join form, exactly as before collections were semi-joined, which
  # Sunstone's visitor turns into a nested filter.
  test "a Sunstone model keeps the join" do
    assert_sql(<<-SQL, SunstoneAccount.filter(photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL

    assert_sql(<<-SQL, SunstoneAccount.filter(photos: {comments: {body: 'x'}}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      LEFT OUTER JOIN comments ON comments.photo_id = photos.id
      WHERE comments.body = 'x'
    SQL

    assert_sql(<<-SQL, SunstoneAccount.filter(photo_ids: [1, 2]))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.id IN (1, 2)
    SQL

    assert_sql(<<-SQL, SunstoneAccount.filter(tags: {name: 'x'}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN accounts_tags ON accounts_tags.account_id = accounts.id
      LEFT OUTER JOIN tags ON tags.id = accounts_tags.tag_id
      WHERE tags.name = 'x'
    SQL

    assert_sql(<<-SQL, SunstoneAccount.filter(accounts_tags: {tag_id: 1}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN accounts_tags ON accounts_tags.account_id = accounts.id
      WHERE accounts_tags.tag_id = 1
    SQL

    # Not supported by the subquery, but joined, so no error.
    assert_sql(<<-SQL, SunstoneAccount.filter(commented_photos: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos photos_accounts_join ON photos_accounts_join.account_id = accounts.id
      LEFT OUTER JOIN comments ON comments.photo_id = photos_accounts_join.id
      LEFT OUTER JOIN photos ON photos.id = comments.photo_id
      WHERE photos.format = 'jpg'
    SQL

    # The predicates carry the association path Sunstone reads.
    predicate = SunstoneAccount.filter(photos: {comments: {body: 'x'}}).arel.ast.cores.first.wheres.first
    assert_kind_of Arel::Attributes::Relation, predicate.left
    assert_equal :comments, predicate.left.name
    assert_equal :photos, predicate.left.relation.name
  end

  # Composite keys ---------------------------------------------------------------

  # TODO: https://github.com/malomalo/activerecord-filter/issues/39
  test "composite-key owner: conditions join, presence raises" do
    assert_sql(<<-SQL, Shelf.filter(books: {title: 'x'}))
      SELECT shelves.* FROM shelves
      LEFT OUTER JOIN books ON books.shelf_aisle = shelves.aisle AND books.shelf_position = shelves.position
      WHERE books.title = 'x'
    SQL

    [true, false, nil, 'true', 'false'].each do |value|
      error = assert_raises(ActiveRecord::UnkownFilterError, value.inspect) { Shelf.filter(books: value).to_sql }
      assert_match(/composite primary key/, error.message)
      assert_match(%r{activerecord-filter/issues/39}, error.message)
    end

    # Joined by the query, presence is whether the joined row exists.
    assert_sql(<<-SQL, Shelf.left_outer_joins(:books).filter(books: false))
      SELECT shelves.* FROM shelves
      LEFT OUTER JOIN books ON books.shelf_aisle = shelves.aisle AND books.shelf_position = shelves.position
      WHERE books.id IS NULL
    SQL
  end

  # Inherited associations ---------------------------------------------------------

  test "an association declared on an abstract class" do
    widget = Widget.create!(name: 'w')
    Note.create!(notable: widget, body: 'x')
    Note.create!(notable_type: 'CollectionJoinTest::Account', notable_id: widget.id, body: 'x')
    plain = Widget.create!(name: 'plain')

    assert_sql(<<-SQL, Widget.filter(notes: {body: 'x'}))
      SELECT widgets.* FROM widgets
      WHERE widgets.id IN (
        SELECT notes.notable_id FROM notes
        WHERE notes.notable_type = 'CollectionJoinTest::Widget' AND notes.body = 'x'
      )
    SQL
    assert_equal [widget.id], Widget.filter(notes: {body: 'x'}).map(&:id)
    assert_equal [widget.id], Widget.filter(notes: true).map(&:id)
    assert_equal [plain.id], Widget.filter(notes: false).map(&:id)
  end

end
