# Lanceur du décodeur Antiope (garde __main__ indispensable pour multiprocessing sous Windows)
import sys
if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()
    from teletext.antiope import main
    sys.argv[0] = "antiope"
    main()
