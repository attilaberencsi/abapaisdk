"! AI services based on the ISLM completion API.
"! Validates GitHub invoices (PDF) with a vision capable LLM and returns the extracted values.
CLASS zcl_sapdev_abap_ai DEFINITION
  PUBLIC
  FINAL
  CREATE PUBLIC .

  PUBLIC SECTION.
    INTERFACES zif_sapdev_abap_ai.

  PROTECTED SECTION.
  PRIVATE SECTION.
    TYPES:
      BEGIN OF ty_check,
        name    TYPE string,
        missing TYPE abap_bool,
      END OF ty_check,
      ty_checks TYPE STANDARD TABLE OF ty_check WITH EMPTY KEY.

    CONSTANTS gc_islm_scenario TYPE islm_de_sbs_is_name VALUE 'ZSAPDEV_GENAI_ABAP'.

    METHODS validate
      IMPORTING iv_pdf                 TYPE xstring
                iv_use_response_format TYPE abap_bool
      RETURNING VALUE(rs_result)       TYPE zif_sapdev_abap_ai=>ty_validation_result.

    METHODS call_llm
      IMPORTING iv_pdf                 TYPE xstring
                iv_use_response_format TYPE abap_bool
      RETURNING VALUE(rv_response)     TYPE string
      RAISING   cx_aic_api_factory
                cx_aic_completion_api.

    METHODS get_invoice_schema
      RETURNING VALUE(rv_schema) TYPE string.

    METHODS extract_json
      IMPORTING iv_text        TYPE string
      RETURNING VALUE(rv_json) TYPE string.

    METHODS is_number_present
      IMPORTING iv_json           TYPE string
                iv_key            TYPE string
      RETURNING VALUE(rv_present) TYPE abap_bool.

    METHODS check_mandatory_elements
      IMPORTING is_invoice        TYPE zif_sapdev_abap_ai=>ty_github_invoice
                iv_json           TYPE string
                iv_forced_keys    TYPE abap_bool DEFAULT abap_false
      RETURNING VALUE(rt_missing) TYPE string_table.

    METHODS check_consistency
      IMPORTING is_invoice         TYPE zif_sapdev_abap_ai=>ty_github_invoice
      RETURNING VALUE(rt_messages) TYPE string_table.

    METHODS build_fields
      IMPORTING is_invoice       TYPE zif_sapdev_abap_ai=>ty_github_invoice
      RETURNING VALUE(rt_fields) TYPE zif_sapdev_abap_ai=>ty_fields.

    METHODS format_date
      IMPORTING iv_date        TYPE d
      RETURNING VALUE(rv_text) TYPE string.
ENDCLASS.



CLASS zcl_sapdev_abap_ai IMPLEMENTATION.

  METHOD zif_sapdev_abap_ai~validate_github_invoice.
    " Variant 1: the expected field names are listed in the system prompt, the LLM answers with free text
    " that is expected to be JSON. Works with every model that accepts PDFs (also Anthropic Claude),
    " but nothing forces the LLM to follow the format: the answer is cut out and parsed on a best effort basis.
    rs_result = validate( iv_pdf                 = iv_pdf
                          iv_use_response_format = abap_false ).
  ENDMETHOD.


  METHOD zif_sapdev_abap_ai~validate_github_invoice_str.
    " Variant 2: the expected structure is handed over as JSON schema (ISLM response format), see CALL_LLM.
    "
    " Findings about the ISLM response format (investigated in the ABAP GenAI SDK, package SAIC_COMPLETION_API):
    "  - API: IF_AIC_COMPLETION_API~DEFINE_RESPONSE_FORMAT( )->JSON_SCHEMA( )->FROM_STRING( schema ).
    "    The schema must be a JSON string (it is syntax checked). There is no ABAP type based variant:
    "    CL_AIC_RESPONSE_FORMAT=>FROM_TYPEDESCR is commented out in the SDK.
    "  - Model support: AIC_MODEL_ID=>SUPPORTS_RESPONSE_FORMAT. Available for GPT-4.1/4o/5, o-series,
    "    Gemini 2.5 Flash/Pro, Mistral medium/small, Cohere Command A. NOT available for any Anthropic Claude
    "    model, for Gemini 2.0 and for Titan/Nova/Llama. For unsupported models DEFINE_RESPONSE_FORMAT raises
    "    CX_AIC_APPLICATION (message AIC_APPL_ERR 122). Media (PDF) input is a separate feature flag
    "    (SUPPORTS_MEDIA); the scenario ZSAPDEV_GENAI_ABAP runs on gemini-2.5-flash, which supports both.
    "  - The answer still arrives as a string in GET_COMPLETION( ). GET_RESPONSE_FORMAT_REFUSAL( ) tells whether
    "    the LLM refused the format. Streaming cannot be combined with functions, the response format can.
    "  - CL_AIC_JSON_SCHEMA=>CREATE_FROM_TYPEDESCR( ) can derive a schema from an ABAP type, but: it returns an
    "    internal property/value table (needs an own serializer), has no field descriptions, marks ALL fields
    "    as required, always emits additionalProperties = false (not sure that the Gemini backend accepts this)
    "    and rejects the types D, T, X and XSTRING with CX_AIC_JSON_INVALID_TYPE. Therefore the schema is
    "    written by hand here (GET_INVOICE_SCHEMA), with a description per field and dates as ISO strings.
    "  - Consequence of the required fields: the LLM cannot omit a value that is not on the document, it
    "    returns '' or 0 instead. 'Initial' is therefore treated as 'missing'; a tax of 0 and a missing tax can
    "    not be told apart any more, so Tax and Balance due are not checked for presence in this variant.
    rs_result = validate( iv_pdf                 = iv_pdf
                          iv_use_response_format = abap_true ).
  ENDMETHOD.


  METHOD validate.
    IF iv_pdf IS INITIAL.
      APPEND `No PDF document supplied` TO rs_result-messages.
      RETURN.
    ENDIF.

    TRY.
        rs_result-llm_response = call_llm( iv_pdf                 = iv_pdf
                                           iv_use_response_format = iv_use_response_format ).
      CATCH cx_aic_api_factory INTO DATA(lx_factory).
        APPEND lx_factory->get_longtext( ) TO rs_result-messages.
        RETURN.
      CATCH cx_aic_completion_api INTO DATA(lx_completion).
        APPEND lx_completion->get_longtext( ) TO rs_result-messages.
        RETURN.
      CATCH cx_aic_application INTO DATA(lx_application).
        " e.g. the LLM of the scenario does not support response formats
        APPEND lx_application->get_longtext( ) TO rs_result-messages.
        RETURN.
    ENDTRY.

    DATA(lv_json) = extract_json( rs_result-llm_response ).
    TRY.
        /ui2/cl_json=>deserialize( EXPORTING json = lv_json
                                   CHANGING  data = rs_result-invoice ).
      CATCH cx_root INTO DATA(lx_parse).
        APPEND |Cannot parse the answer of the LLM: { lx_parse->get_text( ) }| TO rs_result-messages.
        RETURN.
    ENDTRY.

    rs_result-missing_fields = check_mandatory_elements( is_invoice     = rs_result-invoice
                                                         iv_json        = lv_json
                                                         iv_forced_keys = iv_use_response_format ).
    rs_result-messages       = check_consistency( rs_result-invoice ).
    rs_result-fields         = build_fields( rs_result-invoice ).
    rs_result-is_valid       = xsdbool( rs_result-missing_fields IS INITIAL AND rs_result-messages IS INITIAL ).
  ENDMETHOD.

  METHOD call_llm.
    " Same ISLM call pattern as in ZDEMO_ISLM_SIMPLE, with the PDF as media message
    DATA lv_system_role TYPE string.

    IF iv_use_response_format = abap_true.
      " The structure (keys, types, descriptions) is defined by the JSON schema, the prompt only sets the role
      lv_system_role =
        |You are an invoice data extraction engine. Read the attached invoice PDF and fill the response | &&
        |schema. Never invent values: use an empty string or 0 when a value is not on the document.|.
    ELSE.
      lv_system_role =
        |You are an invoice data extraction engine. Read the attached invoice PDF and return ONE JSON object | &&
        |and nothing else: no markdown, no code fences, no comments. Never invent values: omit a key when the | &&
        |value is not on the document. Dates use the format YYYY-MM-DD. Amounts and quantities are plain numbers | &&
        |without currency symbols or thousand separators; negative amounts are negative numbers. | &&
        |Use exactly these keys: | &&
        |supplier_name, supplier_address (one string), invoice_number, invoice_date, terms, due_date, | &&
        |currency (ISO code), bill_to_name, bill_to_address (one string), bill_to_vat_id, | &&
        |line_items (array of objects with quantity, description, service_period_from, service_period_to, rate, amount), | &&
        |subtotal, tax, invoice_total, applied_amount (sum of the applied transactions), balance_due.|.
    ENDIF.

    DATA(lo_api) = cl_aic_islm_compl_api_factory=>get( )->create_instance( islm_scenario = gc_islm_scenario ).
    IF iv_use_response_format = abap_true.
      " Raises CX_AIC_APPLICATION if the LLM does not support response formats
      lo_api->define_response_format( )->json_schema( )->from_string( get_invoice_schema( ) ).
    ENDIF.
    DATA(lo_container) = lo_api->create_message_container( ).
    lo_container->set_system_role( system_role = lv_system_role ).
    lo_container->add_user_media_message(
      )->add_media( aic_media_type=>document_pdf
      )->set_media_data( cl_http_utility=>encode_x_base64( iv_pdf )
      )->add_text( `Extract the invoice data from this PDF as specified.` ).

    DATA(lo_api_result) = lo_api->execute_for_messages( messages = lo_container ).

    rv_response = lo_api_result->get_completion( ).

    DATA(prompt_token_count) = lo_api_result->get_prompt_token_count( ).
    DATA(answer_token_count) = lo_api_result->get_completion_token_count( ).
    DATA(total_token_count) = lo_api_result->get_total_token_count( ).

    IF total_token_count <> ( answer_token_count + prompt_token_count ).
      BREAK-POINT.
    ENDIF.
  ENDMETHOD.


  METHOD get_invoice_schema.
    " Hand written JSON schema of ZIF_SAPDEV_ABAP_AI=>TY_GITHUB_INVOICE. Kept deliberately simple (type, properties,
    " required, items, description) as the supported subset differs between LLM vendors; additionalProperties
    " and nullable types are left out for that reason. Every property is required (see the notes in
    " ZIF_SAPDEV_ABAP_AI~VALIDATE_GITHUB_INVOICE_STR). Keys equal the component names of the ABAP structure.
    rv_schema =
      `{"type":"object","properties":{` &&
      `"supplier_name":{"type":"string","description":"Name of the company that issued the invoice"},` &&
      `"supplier_address":{"type":"string","description":"Address of the issuer as one string"},` &&
      `"invoice_number":{"type":"string","description":"Invoice number, e.g. INV123456789"},` &&
      `"invoice_date":{"type":"string","description":"Invoice date as YYYY-MM-DD"},` &&
      `"terms":{"type":"string","description":"Payment terms, e.g. Due Upon Receipt"},` &&
      `"due_date":{"type":"string","description":"Due date as YYYY-MM-DD"},` &&
      `"currency":{"type":"string","description":"ISO currency code of the invoice, e.g. USD"},` &&
      `"bill_to_name":{"type":"string","description":"Name of the invoice recipient (BILL TO)"},` &&
      `"bill_to_address":{"type":"string","description":"Address of the invoice recipient as one string"},` &&
      `"bill_to_vat_id":{"type":"string","description":"VAT ID of the invoice recipient"},` &&
      `"line_items":{"type":"array","description":"Invoice lines","items":{"type":"object","properties":{` &&
      `"quantity":{"type":"number","description":"Quantity of the line"},` &&
      `"description":{"type":"string","description":"Description of the line"},` &&
      `"service_period_from":{"type":"string","description":"Start of the service period as YYYY-MM-DD"},` &&
      `"service_period_to":{"type":"string","description":"End of the service period as YYYY-MM-DD"},` &&
      `"rate":{"type":"number","description":"Unit price, plain number without currency symbol"},` &&
      `"amount":{"type":"number","description":"Line amount, plain number without currency symbol"}},` &&
      `"required":["quantity","description","service_period_from","service_period_to","rate","amount"]}},` &&
      `"subtotal":{"type":"number","description":"Subtotal before tax"},` &&
      `"tax":{"type":"number","description":"Tax amount, 0 if none"},` &&
      `"invoice_total":{"type":"number","description":"Invoice total"},` &&
      `"applied_amount":{"type":"number","description":"Sum of the applied transactions, negative number"},` &&
      `"balance_due":{"type":"number","description":"Balance due"}},` &&
      `"required":["supplier_name","supplier_address","invoice_number","invoice_date","terms","due_date",` &&
      `"currency","bill_to_name","bill_to_address","bill_to_vat_id","line_items","subtotal","tax",` &&
      `"invoice_total","applied_amount","balance_due"]}`.
  ENDMETHOD.


  METHOD extract_json.
    " LLMs sometimes wrap the JSON in text or code fences: keep what is between the outer braces
    DATA(lv_start) = find( val = iv_text sub = `{` ).
    DATA(lv_end)   = find( val = iv_text sub = `}` occ = -1 ).
    IF lv_start >= 0 AND lv_end > lv_start.
      rv_json = substring( val = iv_text off = lv_start len = lv_end - lv_start + 1 ).
    ELSE.
      rv_json = iv_text.
    ENDIF.
  ENDMETHOD.


  METHOD is_number_present.
    " A value of 0 is legitimate (e.g. tax) but cannot be told apart from a missing one after parsing
    rv_present = xsdbool( contains( val = iv_json regex = `"` && iv_key && `"\s*:\s*-?[0-9]` ) ).
  ENDMETHOD.


  METHOD check_mandatory_elements.
    DATA(lt_checks) = VALUE ty_checks(
      ( name = `Supplier name`    missing = xsdbool( is_invoice-supplier_name    IS INITIAL ) )
      ( name = `Supplier address` missing = xsdbool( is_invoice-supplier_address IS INITIAL ) )
      ( name = `Invoice number`   missing = xsdbool( is_invoice-invoice_number   IS INITIAL ) )
      ( name = `Invoice date`     missing = xsdbool( is_invoice-invoice_date     IS INITIAL ) )
      ( name = `Terms`            missing = xsdbool( is_invoice-terms            IS INITIAL ) )
      ( name = `Due date`         missing = xsdbool( is_invoice-due_date         IS INITIAL ) )
      ( name = `Currency`         missing = xsdbool( is_invoice-currency         IS INITIAL ) )
      ( name = `Bill to name`     missing = xsdbool( is_invoice-bill_to_name     IS INITIAL ) )
      ( name = `Bill to address`  missing = xsdbool( is_invoice-bill_to_address  IS INITIAL ) )
      ( name = `Bill to VAT ID`   missing = xsdbool( is_invoice-bill_to_vat_id   IS INITIAL ) )
      ( name = `Subtotal`         missing = xsdbool( is_number_present( iv_json = iv_json iv_key = `subtotal` )      = abap_false ) )
      ( name = `Tax`              missing = xsdbool( is_number_present( iv_json = iv_json iv_key = `tax` )           = abap_false ) )
      ( name = `Invoice total`    missing = xsdbool( is_number_present( iv_json = iv_json iv_key = `invoice_total` ) = abap_false ) )
      ( name = `Balance due`      missing = xsdbool( is_number_present( iv_json = iv_json iv_key = `balance_due` )   = abap_false ) ) ).

    IF iv_forced_keys = abap_true.
      " Response format: every key is always present, so presence says nothing. A missing value comes back
      " as 0: subtotal and total must not be 0; tax and balance due may legitimately be 0 and are not checked.
      DELETE lt_checks WHERE name = `Subtotal` OR name = `Tax` OR name = `Invoice total` OR name = `Balance due`.
      APPEND VALUE #( name = `Subtotal`      missing = xsdbool( is_invoice-subtotal      IS INITIAL ) ) TO lt_checks.
      APPEND VALUE #( name = `Invoice total` missing = xsdbool( is_invoice-invoice_total IS INITIAL ) ) TO lt_checks.
    ENDIF.

    rt_missing = VALUE #( FOR ls_check IN lt_checks WHERE ( missing = abap_true ) ( ls_check-name ) ).

    IF is_invoice-line_items IS INITIAL.
      APPEND `Line items` TO rt_missing.
      RETURN.
    ENDIF.

    LOOP AT is_invoice-line_items ASSIGNING FIELD-SYMBOL(<ls_line>).
      DATA(lv_line) = sy-tabix.
      IF <ls_line>-description IS INITIAL.
        APPEND |Line item { lv_line }: description| TO rt_missing.
      ENDIF.
      IF <ls_line>-quantity IS INITIAL.
        APPEND |Line item { lv_line }: quantity| TO rt_missing.
      ENDIF.
      IF <ls_line>-rate IS INITIAL.
        APPEND |Line item { lv_line }: rate| TO rt_missing.
      ENDIF.
      IF <ls_line>-amount IS INITIAL.
        APPEND |Line item { lv_line }: amount| TO rt_missing.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.


  METHOD check_consistency.
    IF is_invoice-supplier_name IS NOT INITIAL AND to_upper( is_invoice-supplier_name ) NS `GITHUB`.
      APPEND |Supplier '{ is_invoice-supplier_name }' is not GitHub| TO rt_messages.
    ENDIF.

    DATA(lv_lines_total) = REDUCE zif_sapdev_abap_ai=>ty_amount(
      INIT sum = CONV zif_sapdev_abap_ai=>ty_amount( 0 )
      FOR ls_line IN is_invoice-line_items
      NEXT sum = sum + ls_line-amount ).
    IF is_invoice-line_items IS NOT INITIAL AND lv_lines_total <> is_invoice-subtotal.
      APPEND |Sum of the line amounts ({ lv_lines_total }) differs from the subtotal ({ is_invoice-subtotal })| TO rt_messages.
    ENDIF.

    IF is_invoice-subtotal + is_invoice-tax <> is_invoice-invoice_total.
      APPEND |Subtotal + tax ({ is_invoice-subtotal + is_invoice-tax }) differs from the invoice total ({ is_invoice-invoice_total })| TO rt_messages.
    ENDIF.

    IF is_invoice-invoice_total + is_invoice-applied_amount <> is_invoice-balance_due.
      APPEND |Invoice total + applied transactions ({ is_invoice-invoice_total + is_invoice-applied_amount }) differs from the balance due ({ is_invoice-balance_due })| TO rt_messages.
    ENDIF.

    IF is_invoice-invoice_date IS NOT INITIAL AND is_invoice-due_date IS NOT INITIAL
       AND is_invoice-due_date < is_invoice-invoice_date.
      APPEND `Due date is before the invoice date` TO rt_messages.
    ENDIF.
  ENDMETHOD.


  METHOD build_fields.
    rt_fields = VALUE #(
      ( name = `Supplier name`    value = is_invoice-supplier_name )
      ( name = `Supplier address` value = is_invoice-supplier_address )
      ( name = `Invoice number`   value = is_invoice-invoice_number )
      ( name = `Invoice date`     value = format_date( is_invoice-invoice_date ) )
      ( name = `Terms`            value = is_invoice-terms )
      ( name = `Due date`         value = format_date( is_invoice-due_date ) )
      ( name = `Currency`         value = is_invoice-currency )
      ( name = `Bill to name`     value = is_invoice-bill_to_name )
      ( name = `Bill to address`  value = is_invoice-bill_to_address )
      ( name = `Bill to VAT ID`   value = is_invoice-bill_to_vat_id ) ).

    LOOP AT is_invoice-line_items ASSIGNING FIELD-SYMBOL(<ls_line>).
      DATA(lv_line) = sy-tabix.
      APPEND VALUE #( name = |Line item { lv_line } - Description|    value = <ls_line>-description ) TO rt_fields.
      APPEND VALUE #( name = |Line item { lv_line } - Quantity|       value = |{ <ls_line>-quantity }| ) TO rt_fields.
      APPEND VALUE #( name = |Line item { lv_line } - Period from|    value = format_date( <ls_line>-service_period_from ) ) TO rt_fields.
      APPEND VALUE #( name = |Line item { lv_line } - Period to|      value = format_date( <ls_line>-service_period_to ) ) TO rt_fields.
      APPEND VALUE #( name = |Line item { lv_line } - Rate|           value = |{ <ls_line>-rate }| ) TO rt_fields.
      APPEND VALUE #( name = |Line item { lv_line } - Amount|         value = |{ <ls_line>-amount }| ) TO rt_fields.
    ENDLOOP.

    APPEND VALUE #( name = `Subtotal`                value = |{ is_invoice-subtotal }| ) TO rt_fields.
    APPEND VALUE #( name = `Tax`                     value = |{ is_invoice-tax }| ) TO rt_fields.
    APPEND VALUE #( name = `Invoice total`           value = |{ is_invoice-invoice_total }| ) TO rt_fields.
    APPEND VALUE #( name = `Applied transactions`    value = |{ is_invoice-applied_amount }| ) TO rt_fields.
    APPEND VALUE #( name = `Balance due`             value = |{ is_invoice-balance_due }| ) TO rt_fields.
  ENDMETHOD.


  METHOD format_date.
    IF iv_date IS NOT INITIAL.
      rv_text = |{ iv_date DATE = ISO }|.
    ENDIF.
  ENDMETHOD.

ENDCLASS.
