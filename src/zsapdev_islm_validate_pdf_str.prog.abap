"! Validates a GitHub invoice PDF with a vision capable LLM (ISLM).
"!
"! The user browses for the PDF on the frontend. The report calls ZCL_SAPDEV_ABAP_AI, shows whether all
"! mandatory elements are present on the invoice, and then the extracted name/value pairs.
"! F3 (Back) leads from the first list to the second one.
REPORT zsapdev_islm_validate_pdf_str.

PARAMETERS p_file TYPE localfile LOWER CASE OBLIGATORY.

" Demo: compare both ways of telling the LLM what to return
"  - without response format: field names are listed in the system prompt (VALIDATE_GITHUB_INVOICE)
"  - with response format:    the structure is passed as JSON schema       (VALIDATE_GITHUB_INVOICE_STR)
"    This needs an LLM that supports response formats, e.g. gemini-2.5-flash (not Anthropic Claude).
PARAMETERS p_plain RADIOBUTTON GROUP mod DEFAULT 'X'.
PARAMETERS p_resp  RADIOBUTTON GROUP mod.

CLASS lcl_report DEFINITION FINAL.
  PUBLIC SECTION.
    CLASS-METHODS browse
      CHANGING cv_file TYPE localfile.

    CLASS-METHODS run
      IMPORTING iv_file                 TYPE localfile
                iv_use_response_format TYPE abap_bool.

  PRIVATE SECTION.
    TYPES:
      BEGIN OF ty_check_row,
        status TYPE c LENGTH 12,
        text   TYPE string,
      END OF ty_check_row,
      ty_check_rows TYPE STANDARD TABLE OF ty_check_row WITH EMPTY KEY.

    CLASS-METHODS read_pdf
      IMPORTING iv_file       TYPE localfile
      RETURNING VALUE(rv_pdf) TYPE xstring.

    CLASS-METHODS build_check_rows
      IMPORTING is_result      TYPE zif_sapdev_abap_ai=>ty_validation_result
      RETURNING VALUE(rt_rows) TYPE ty_check_rows.

    CLASS-METHODS display_alv
      IMPORTING iv_title TYPE lvc_title
      CHANGING  ct_table TYPE STANDARD TABLE.
ENDCLASS.

CLASS lcl_report IMPLEMENTATION.
  METHOD browse.
    DATA lt_files TYPE filetable.
    DATA lv_rc    TYPE i.

    cl_gui_frontend_services=>file_open_dialog(
      EXPORTING  window_title = `Select the invoice PDF`
                 file_filter  = `PDF files (*.pdf)|*.pdf`
      CHANGING   file_table   = lt_files
                 rc           = lv_rc
      EXCEPTIONS OTHERS       = 1 ).
    IF sy-subrc = 0 AND lv_rc > 0.
      cv_file = lt_files[ 1 ]-filename.
    ENDIF.
  ENDMETHOD.

  METHOD run.
    DATA(lv_pdf) = read_pdf( iv_file ).
    IF lv_pdf IS INITIAL.
      MESSAGE |File { iv_file } could not be read| TYPE 'S' DISPLAY LIKE 'E'.
      RETURN.
    ENDIF.

    DATA(lo_ai) = CAST zif_sapdev_abap_ai( NEW zcl_sapdev_abap_ai( ) ).
    DATA(ls_result) = COND zif_sapdev_abap_ai=>ty_validation_result(
      WHEN iv_use_response_format = abap_true
      THEN lo_ai->validate_github_invoice_str( lv_pdf )
      ELSE lo_ai->validate_github_invoice( lv_pdf ) ).

    DATA(lv_mode) = COND string( WHEN iv_use_response_format = abap_true
                                 THEN `with response format` ELSE `without response format` ).
    DATA(lt_rows) = build_check_rows( ls_result ).
    display_alv( EXPORTING iv_title = |Invoice validation ({ lv_mode }): { COND string( WHEN ls_result-is_valid = abap_true THEN `valid` ELSE `NOT valid` ) }|
                 CHANGING  ct_table = lt_rows ).

    IF ls_result-fields IS NOT INITIAL.
      display_alv( EXPORTING iv_title = |Fields found on the invoice|
                   CHANGING  ct_table = ls_result-fields ).
    ENDIF.
  ENDMETHOD.

  METHOD read_pdf.
    DATA lt_solix TYPE solix_tab.
    DATA lv_len   TYPE i.

    cl_gui_frontend_services=>gui_upload(
      EXPORTING  filename   = CONV string( iv_file )
                 filetype   = 'BIN'
      IMPORTING  filelength = lv_len
      CHANGING   data_tab   = lt_solix
      EXCEPTIONS OTHERS     = 1 ).
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.

    rv_pdf = cl_bcs_convert=>solix_to_xstring( it_solix = lt_solix
                                               iv_size  = lv_len ).
  ENDMETHOD.

  METHOD build_check_rows.
    rt_rows = VALUE #( ( status = COND #( WHEN is_result-is_valid = abap_true THEN `VALID` ELSE `NOT VALID` )
                         text   = COND #( WHEN is_result-is_valid = abap_true
                                          THEN `All mandatory elements are present and the amounts are consistent`
                                          ELSE `The invoice does not pass the validation` ) ) ).

    LOOP AT is_result-missing_fields ASSIGNING FIELD-SYMBOL(<lv_missing>).
      APPEND VALUE #( status = `MISSING` text = <lv_missing> ) TO rt_rows.
    ENDLOOP.
    LOOP AT is_result-messages ASSIGNING FIELD-SYMBOL(<lv_message>).
      APPEND VALUE #( status = `FINDING` text = <lv_message> ) TO rt_rows.
    ENDLOOP.
  ENDMETHOD.

  METHOD display_alv.
    TRY.
        cl_salv_table=>factory(
          IMPORTING r_salv_table = DATA(lo_alv)
          CHANGING  t_table      = ct_table ).

        lo_alv->get_functions( )->set_all( abap_true ).
        lo_alv->get_columns( )->set_optimize( abap_true ).
        lo_alv->get_display_settings( )->set_list_header( iv_title ).
        lo_alv->get_display_settings( )->set_striped_pattern( abap_true ).
        lo_alv->display( ).
      CATCH cx_salv_msg INTO DATA(lx_salv).
        MESSAGE lx_salv TYPE 'E'.
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

AT SELECTION-SCREEN ON VALUE-REQUEST FOR p_file.
  lcl_report=>browse( CHANGING cv_file = p_file ).

START-OF-SELECTION.
  lcl_report=>run( iv_file                 = p_file
                   iv_use_response_format = p_resp ).
