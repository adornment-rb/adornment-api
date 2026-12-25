# frozen_string_literal: true

module Shop
  class CategoriesEndpoint
    include Adornment::API::Endpoint[prefix: "/categories", tags: ["Categories"]]

    Get "/"
    Operation summary: "List categories"
    Output [CategoryResponse], description: "All of them, by name"
    Params categories: Dep[CategoryRepository]
    def index(categories:) = categories.all

    Get "/tree"
    Operation summary: "The category tree"
    Output [CategoryTreeResponse], description: "The top-level categories, by name"
    Params categories: Dep[CategoryRepository]
    def tree(categories:) = categories.tree

    Get "/{id}"
    Operation summary: "Show a category"
    Output CategoryResponse
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], categories: Dep[CategoryRepository]
    def show(id:, categories:) = categories.find!(id)

    Post "/"
    Operation summary: "Create categories", description: "A category with its subcategories, at any depth. Admins only."
    Output CategoryTreeResponse, status: 201, headers: { "Location" => String }, description: "The category, with the subcategories created with it"
    Raises ConflictError
    Params category: Body[CreateCategoryRequest], categories: Dep[CategoryRepository], _admin: Dep[RequireAdmin],
           response: Response
    def create(category:, categories:, _admin:, response:)
      created = categories.create(category)
      response.headers["Location"] = "/categories/#{created[:id]}"
      created
    end
  end
end
