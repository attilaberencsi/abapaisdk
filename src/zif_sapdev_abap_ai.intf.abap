"! <p class="shorttext synchronized">AI services based on ISLM completions</p>
INTERFACE zif_sapdev_abap_ai
  PUBLIC .

  TYPES ty_amount   TYPE p LENGTH 15 DECIMALS 2.
  TYPES ty_quantity TYPE p LENGTH 15 DECIMALS 4.

  "! One invoice line
  TYPES:
    BEGIN OF ty_invoice_line,
      quantity            TYPE ty_quantity,
      description         TYPE string,
      service_period_from TYPE d,
      service_period_to   TYPE d,
      rate                TYPE ty_amount,
      amount              TYPE ty_amount,
    END OF ty_invoice_line,
    ty_invoice_lines TYPE STANDARD TABLE OF ty_invoice_line WITH EMPTY KEY.

  "! Data read from a GitHub invoice, ready to be checked against SAP master data
  "! (supplier, customer, VAT ID, currency, ...)
  TYPES:
    BEGIN OF ty_github_invoice,
      supplier_name    TYPE string,
      supplier_address TYPE string,
      invoice_number   TYPE string,
      invoice_date     TYPE d,
      terms            TYPE string,
      due_date         TYPE d,
      currency         TYPE string,
      bill_to_name     TYPE string,
      bill_to_address  TYPE string,
      bill_to_vat_id   TYPE string,
      line_items       TYPE ty_invoice_lines,
      subtotal         TYPE ty_amount,
      tax              TYPE ty_amount,
      invoice_total    TYPE ty_amount,
      applied_amount   TYPE ty_amount,
      balance_due      TYPE ty_amount,
    END OF ty_github_invoice.

  "! Name/value pair of a field found on the document
  TYPES:
    BEGIN OF ty_field,
      name  TYPE string,
      value TYPE string,
    END OF ty_field,
    ty_fields TYPE STANDARD TABLE OF ty_field WITH EMPTY KEY.

  "! Result of the invoice validation
  "! @parameter is_valid        | All mandatory elements are present and the amounts are consistent
  "! @parameter invoice         | Structured invoice data
  "! @parameter fields          | The same data as name/value pairs
  "! @parameter missing_fields  | Mandatory elements that were not found on the document
  "! @parameter messages        | Further findings (inconsistencies, technical errors)
  "! @parameter llm_response    | Raw answer of the LLM
  TYPES:
    BEGIN OF ty_validation_result,
      is_valid       TYPE abap_bool,
      invoice        TYPE ty_github_invoice,
      fields         TYPE ty_fields,
      missing_fields TYPE string_table,
      messages       TYPE string_table,
      llm_response   TYPE string,
    END OF ty_validation_result.

  "! Reads a GitHub invoice PDF with the ISLM completion API, checks that all mandatory
  "! elements are present and returns the extracted values.
  "! @parameter iv_pdf    | PDF document
  "! @parameter rs_result | Validation result including the structured invoice data
  METHODS validate_github_invoice
    IMPORTING iv_pdf           TYPE xstring
    RETURNING VALUE(rs_result) TYPE ty_validation_result.

  "! Same as {@link .meth:validate_github_invoice}, but the expected invoice structure is passed to the LLM
  "! as a JSON schema (structured output / response format) instead of being described in the system prompt.
  "! Requires an LLM that supports response formats, e.g. GPT-4.1/4o/5, o-series, Gemini 2.5, Mistral medium/small.
  "! Anthropic Claude models do not support it (see AIC_MODEL_ID=>SUPPORTS_RESPONSE_FORMAT).
  "! @parameter iv_pdf    | PDF document
  "! @parameter rs_result | Validation result including the structured invoice data
  METHODS validate_github_invoice_str
    IMPORTING iv_pdf           TYPE xstring
    RETURNING VALUE(rs_result) TYPE ty_validation_result.

ENDINTERFACE.
